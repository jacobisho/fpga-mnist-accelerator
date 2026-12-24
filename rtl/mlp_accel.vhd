-- int8 784-32-10 network. LANES neurons are worked on at the same time, each
-- lane doing one multiply-accumulate per clock. Load the image while busy is
-- low, then pulse start. The 10 logits come out one per clock with logit_valid,
-- and digit and cycles are good once done pulses.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.weights_pkg.all;

entity mlp_accel is
    generic (
        LANES : positive := 32
    );
    port (
        clk : in std_logic;
        rst : in std_logic;
        we : in std_logic;
        waddr : in unsigned(9 downto 0);
        wdata : in signed(7 downto 0);
        start : in std_logic;
        busy : out std_logic;
        done : out std_logic;
        digit : out unsigned(3 downto 0);
        cycles : out unsigned(15 downto 0);
        logit_valid : out std_logic;
        logit : out signed(31 downto 0)
    );
end mlp_accel;

architecture rtl of mlp_accel is
    -- neurons are done in groups of LANES
    constant G1 : positive := (N_HIDDEN + LANES - 1) / LANES;
    constant G2 : positive := (N_OUT + LANES - 1) / LANES;
    constant DEPTH : positive := G1 * N_IN + G2 * N_HIDDEN;

    type byte_vec is array (natural range <>) of signed(7 downto 0);
    type word_vec is array (natural range <>) of signed(31 downto 0);

    -- Each lane has its own ROM so all lanes can read in the same clock.
    -- Weights are stored in the order they get used, so one counter addresses
    -- both layers. Unused lanes in the last group hold zeros.
    function lane_rom (lane : natural) return byte_vec is
        variable r : byte_vec(0 to DEPTH - 1) := (others => (others => '0'));
        variable n : natural;
    begin
        for g in 0 to G1 - 1 loop
            n := g * LANES + lane;
            if n < N_HIDDEN then
                for i in 0 to N_IN - 1 loop
                    r(g * N_IN + i) := to_signed(W1(n * N_IN + i), 8);
                end loop;
            end if;
        end loop;
        for g in 0 to G2 - 1 loop
            n := g * LANES + lane;
            if n < N_OUT then
                for i in 0 to N_HIDDEN - 1 loop
                    r(G1 * N_IN + g * N_HIDDEN + i) := to_signed(W2(n * N_HIDDEN + i), 8);
                end loop;
            end if;
        end loop;
        return r;
    end function;

    -- one bias per group for this lane, layer 1 groups then layer 2 groups
    function lane_bias (lane : natural) return int_vec is
        variable r : int_vec(0 to G1 + G2 - 1) := (others => 0);
    begin
        for g in 0 to G1 - 1 loop
            if g * LANES + lane < N_HIDDEN then
                r(g) := B1(g * LANES + lane);
            end if;
        end loop;
        for g in 0 to G2 - 1 loop
            if g * LANES + lane < N_OUT then
                r(G1 + g) := B2(g * LANES + lane);
            end if;
        end loop;
        return r;
    end function;

    -- scale a layer 1 sum back to 0..127, which is also the ReLU
    function requant (a : signed(31 downto 0)) return signed is
        variable t : signed(48 downto 0);
    begin
        t := resize(a * to_signed(RQ_MULT, 16), 49) + shift_left(to_signed(1, 49), RQ_SHIFT - 1);
        t := shift_right(t, RQ_SHIFT);
        if t < 0 then
            return to_signed(0, 8);
        elsif t > 127 then
            return to_signed(127, 8);
        end if;
        return resize(t, 8);
    end function;

    type state_t is (IDLE, LOAD_BIAS, RUN, DRAIN, STORE, FINISH);
    signal state : state_t := IDLE;

    signal x_ram : byte_vec(0 to N_IN - 1);
    signal h_reg : byte_vec(0 to N_HIDDEN - 1);
    signal x_q, h_q, act : signed(7 downto 0);
    signal acc : word_vec(0 to LANES - 1);

    signal layer2 : std_logic := '0';
    signal grp : natural range 0 to G1 + G2 - 1 := 0; -- counts on into layer 2
    signal i : natural range 0 to N_IN - 1 := 0;       -- input being read
    signal p : natural range 0 to LANES - 1 := 0;      -- lane being stored
    signal rom_addr : natural range 0 to DEPTH - 1 := 0;
    signal v1, v2 : std_logic := '0';                  -- data valid down the pipeline
    signal best : signed(31 downto 0);
    signal count : unsigned(15 downto 0) := (others => '0');
begin
    -- image buffer
    process (clk)
    begin
        if rising_edge(clk) then
            if we = '1' then
                x_ram(to_integer(waddr)) <= wdata;
            end if;
            x_q <= x_ram(i);
        end if;
    end process;

    -- hidden values are read with the same one clock delay as x_ram and the ROMs
    process (clk)
    begin
        if rising_edge(clk) then
            h_q <= h_reg(i mod N_HIDDEN);
        end if;
    end process;

    act <= h_q when layer2 = '1' else x_q;

    -- address, then ROM and activation, then product, then accumulate
    g_lane : for k in 0 to LANES - 1 generate
        constant ROM : byte_vec(0 to DEPTH - 1) := lane_rom(k);
        constant BIAS : int_vec(0 to G1 + G2 - 1) := lane_bias(k);
        signal w : signed(7 downto 0);
        signal prod : signed(15 downto 0);
    begin
        process (clk)
        begin
            if rising_edge(clk) then
                w <= ROM(rom_addr);
                prod <= act * w;
                if state = LOAD_BIAS then
                    acc(k) <= to_signed(BIAS(grp), 32);
                elsif v2 = '1' then
                    acc(k) <= acc(k) + prod;
                end if;
            end if;
        end process;
    end generate;

    process (clk)
        variable n : natural;
        variable group_end : boolean;
    begin
        if rising_edge(clk) then
            done <= '0';
            logit_valid <= '0';
            if state = RUN then
                v1 <= '1';
            else
                v1 <= '0';
            end if;
            v2 <= v1;
            if state /= IDLE then
                count <= count + 1;
            end if;

            case state is
                when IDLE =>
                    if start = '1' then
                        layer2 <= '0';
                        grp <= 0;
                        rom_addr <= 0;
                        count <= (others => '0');
                        state <= LOAD_BIAS;
                    end if;

                when LOAD_BIAS =>
                    i <= 0;
                    state <= RUN;

                when RUN =>
                    if rom_addr /= DEPTH - 1 then
                        rom_addr <= rom_addr + 1;
                    end if;
                    if (layer2 = '0' and i = N_IN - 1) or (layer2 = '1' and i = N_HIDDEN - 1) then
                        state <= DRAIN;
                    else
                        i <= i + 1;
                    end if;

                when DRAIN =>
                    -- the last product is added on the edge that sees v1 low
                    if v1 = '0' then
                        p <= 0;
                        state <= STORE;
                    end if;

                -- one neuron per clock, so there is only one requantize multiplier
                when STORE =>
                    if layer2 = '0' then
                        n := grp * LANES + p;
                        h_reg(n) <= requant(acc(p));
                        group_end := p = LANES - 1 or n = N_HIDDEN - 1;
                    else
                        n := (grp - G1) * LANES + p;
                        logit <= acc(p);
                        logit_valid <= '1';
                        if n = 0 or acc(p) > best then  -- ties keep the lower digit
                            best <= acc(p);
                            digit <= to_unsigned(n, 4);
                        end if;
                        group_end := p = LANES - 1 or n = N_OUT - 1;
                    end if;

                    if not group_end then
                        p <= p + 1;
                    elsif layer2 = '1' and n = N_OUT - 1 then
                        state <= FINISH;
                    else
                        grp <= grp + 1;
                        if layer2 = '0' and n = N_HIDDEN - 1 then
                            layer2 <= '1';
                        end if;
                        state <= LOAD_BIAS;
                    end if;

                when FINISH =>
                    done <= '1';
                    state <= IDLE;
            end case;

            if rst = '1' then
                state <= IDLE;
                done <= '0';
                logit_valid <= '0';
                count <= (others => '0');
            end if;
        end if;
    end process;

    busy <= '0' when state = IDLE else '1';
    cycles <= count;
end rtl;
