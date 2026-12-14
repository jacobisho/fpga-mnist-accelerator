-- mlp_accel.vhd
-- int8 MLP inference engine (784 -> N_HIDDEN -> 10) for MNIST.
--
-- LANES neurons are computed in parallel, one multiply-accumulate per lane per clock.
-- Each lane owns its own weight ROM (block RAM), so all lanes read in the same cycle.
-- Neurons are assigned to lanes round-robin: neuron n lives in lane n mod LANES,
-- group n / LANES. One "group" pass streams every input through all lanes.
--
-- Pipeline per lane (1 MAC/cycle once full):
--   S0 issue address -> S1 ROM + activation read -> S2 multiply -> S3 accumulate
--
-- Results are bit-exact with python/quant.py.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.mlp_weights_pkg.all;

entity mlp_accel is
  generic (
    LANES : positive := 32
  );
  port (
    clk       : in  std_logic;
    rst       : in  std_logic;
    -- image load port: 784 pixels, already quantized to 0..127
    img_we    : in  std_logic;
    img_addr  : in  unsigned(9 downto 0);
    img_data  : in  signed(7 downto 0);
    -- control
    start     : in  std_logic;
    busy      : out std_logic;
    done      : out std_logic;                 -- one-cycle pulse
    class_out : out unsigned(3 downto 0);
    cycles    : out unsigned(31 downto 0);     -- clocks from start to done
    -- logit read-back (for verification)
    logit_sel : in  unsigned(3 downto 0);
    logit_out : out signed(31 downto 0)
  );
end entity;

architecture rtl of mlp_accel is

  constant G1 : positive := (N_HIDDEN + LANES - 1) / LANES;   -- groups in layer 1
  constant G2 : positive := (N_OUT + LANES - 1) / LANES;      -- groups in layer 2

  subtype s8  is signed(7 downto 0);
  subtype s32 is signed(31 downto 0);
  type s8_array  is array (natural range <>) of s8;
  type s32_array is array (natural range <>) of s32;

  -- Weight ROM contents for one lane, built at elaboration time.
  function build_rom(lane, groups, n_in, n_neurons : natural; w : int_array) return s8_array is
    variable r : s8_array(0 to groups * n_in - 1);
    variable n : natural;
  begin
    for g in 0 to groups - 1 loop
      n := g * LANES + lane;
      for i in 0 to n_in - 1 loop
        if n < n_neurons then
          r(g * n_in + i) := to_signed(w(n * n_in + i), 8);
        else
          r(g * n_in + i) := (others => '0');            -- padding lane, contributes nothing
        end if;
      end loop;
    end loop;
    return r;
  end function;

  -- Input image buffer (inferred block RAM)
  signal x_ram : s8_array(0 to N_IN - 1);
  signal x_q   : s8;

  -- Hidden activations and output logits live in registers (small)
  signal h_reg  : s8_array(0 to N_HIDDEN - 1);
  signal logits : s32_array(0 to N_OUT - 1);

  -- Datapath
  signal w_q    : s8_array(0 to LANES - 1);                  -- ROM outputs (S1)
  signal act_q  : s8;                                        -- activation (S1)
  signal prod   : s32_array(0 to LANES - 1);                 -- S2
  signal acc    : s32_array(0 to LANES - 1);                 -- S3
  signal rq     : s32_array(0 to LANES - 1);                 -- requantized hidden value

  -- Control
  type state_t is (IDLE, LOAD_BIAS, RUN, DRAIN, REQUANT, WRITEBACK, ARGMAX, FINISH);
  signal state   : state_t := IDLE;
  signal layer2  : std_logic := '0';
  signal grp     : natural range 0 to G1 - 1 := 0;
  signal idx     : natural range 0 to N_IN - 1 := 0;
  signal v       : std_logic_vector(2 downto 0) := (others => '0');  -- valid: address issued, ROM data, product
  signal rom1_a  : natural range 0 to G1 * N_IN - 1 := 0;
  signal rom2_a  : natural range 0 to G2 * N_HIDDEN - 1 := 0;
  signal best    : s32;
  signal best_k  : natural range 0 to N_OUT - 1 := 0;
  signal k       : natural range 0 to N_OUT := 0;
  signal cyc     : unsigned(31 downto 0) := (others => '0');

begin

  -- Image buffer: write port for the host, registered read port for the engine.
  x_ram_p : process (clk)
  begin
    if rising_edge(clk) then
      if img_we = '1' then
        x_ram(to_integer(img_addr)) <= img_data;
      end if;
      x_q <= x_ram(idx);
    end if;
  end process;

  -- Activation select, aligned with the ROM read (S1)
  act_p : process (clk)
  begin
    if rising_edge(clk) then
      if idx < N_HIDDEN then
        act_q <= h_reg(idx);
      else
        act_q <= (others => '0');
      end if;
    end if;
  end process;

  rom1_a <= grp * N_IN + idx;
  rom2_a <= (grp mod G2) * N_HIDDEN + (idx mod N_HIDDEN);

  -- One weight ROM pair + MAC per lane
  lanes_g : for p in 0 to LANES - 1 generate
    constant ROM1 : s8_array := build_rom(p, G1, N_IN, N_HIDDEN, W1);
    constant ROM2 : s8_array := build_rom(p, G2, N_HIDDEN, N_OUT, W2);
    signal w1_q, w2_q : s8;
  begin
    rom_p : process (clk)
    begin
      if rising_edge(clk) then
        w1_q <= ROM1(rom1_a);
        w2_q <= ROM2(rom2_a);
      end if;
    end process;
    w_q(p) <= w2_q when layer2 = '1' else w1_q;
  end generate;

  -- Main FSM + MAC pipeline
  ctrl_p : process (clk)
    variable a    : s8;
    variable n    : natural;
    variable wide : signed(48 downto 0);
    variable t    : signed(48 downto 0);
  begin
    if rising_edge(clk) then
      done <= '0';

      if rst = '1' then
        state <= IDLE;
        v     <= (others => '0');
        cyc   <= (others => '0');
      else
        if state /= IDLE then
          cyc <= cyc + 1;
        end if;

        -- MAC pipeline runs every cycle; v() says which stages hold real data.
        if layer2 = '1' then a := act_q; else a := x_q; end if;
        for p in 0 to LANES - 1 loop
          prod(p) <= resize(a * w_q(p), 32);                -- S2
          if v(2) = '1' then
            acc(p) <= acc(p) + prod(p);                     -- S3
          end if;
        end loop;
        v(1) <= v(0);
        v(2) <= v(1);

        case state is
          when IDLE =>
            v(0) <= '0';
            if start = '1' then
              cyc    <= (others => '0');
              layer2 <= '0';
              grp    <= 0;
              state  <= LOAD_BIAS;
            end if;

          when LOAD_BIAS =>
            for p in 0 to LANES - 1 loop
              n := grp * LANES + p;
              if layer2 = '0' and n < N_HIDDEN then
                acc(p) <= to_signed(B1(n), 32);
              elsif layer2 = '1' and n < N_OUT then
                acc(p) <= to_signed(B2(n), 32);
              else
                acc(p) <= (others => '0');
              end if;
            end loop;
            idx   <= 0;
            v(0)  <= '1';
            state <= RUN;

          when RUN =>
            -- idx is the address being read this cycle; v(0) tags it as valid.
            if (layer2 = '0' and idx = N_IN - 1) or (layer2 = '1' and idx = N_HIDDEN - 1) then
              v(0)  <= '0';
              idx   <= 0;
              state <= DRAIN;
            else
              idx <= idx + 1;
            end if;

          when DRAIN =>
            -- wait for the last products to reach the accumulators
            if v(0) = '0' and v(1) = '0' and v(2) = '0' then
              state <= REQUANT;
            end if;

          when REQUANT =>
            -- fixed-point rescale: clamp((acc * M1 + 2^(S1-1)) >> S1, 0, 127)
            for p in 0 to LANES - 1 loop
              wide := resize(acc(p) * to_signed(M1, 17), 49);
              t    := shift_right(wide + shift_left(to_signed(1, 49), S1 - 1), S1);
              if t < 0 then
                rq(p) <= (others => '0');
              elsif t > 127 then
                rq(p) <= to_signed(127, 32);
              else
                rq(p) <= resize(t, 32);
              end if;
            end loop;
            state <= WRITEBACK;

          when WRITEBACK =>
            for p in 0 to LANES - 1 loop
              n := grp * LANES + p;
              if layer2 = '0' and n < N_HIDDEN then
                h_reg(n) <= resize(rq(p), 8);
              elsif layer2 = '1' and n < N_OUT then
                logits(n) <= acc(p);
              end if;
            end loop;
            if layer2 = '0' and grp < G1 - 1 then
              grp   <= grp + 1;
              state <= LOAD_BIAS;
            elsif layer2 = '0' then
              layer2 <= '1';
              grp    <= 0;
              state  <= LOAD_BIAS;
            elsif grp < G2 - 1 then
              grp   <= grp + 1;
              state <= LOAD_BIAS;
            else
              k     <= 1;
              state <= ARGMAX;
            end if;

          when ARGMAX =>
            if k = 1 then
              best   <= logits(0);
              best_k <= 0;
            end if;
            if k = 1 and logits(1) > logits(0) then
              best   <= logits(1);
              best_k <= 1;
            elsif k > 1 and logits(k) > best then           -- strict >: first max wins
              best   <= logits(k);
              best_k <= k;
            end if;
            if k = N_OUT - 1 then
              state <= FINISH;
            else
              k <= k + 1;
            end if;

          when FINISH =>
            done  <= '1';
            state <= IDLE;
        end case;
      end if;
    end if;
  end process;

  busy      <= '0' when state = IDLE else '1';
  class_out <= to_unsigned(best_k, 4);
  cycles    <= cyc;
  logit_out <= logits(to_integer(logit_sel)) when to_integer(logit_sel) < N_OUT else (others => '0');

end architecture;
