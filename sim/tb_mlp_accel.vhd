-- tb_mlp_accel.vhd
-- Streams MNIST test images from sim/vectors.txt into the accelerator and checks that
-- every logit and the predicted class match the Python integer model exactly.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;

entity tb_mlp_accel is
  generic (
    LANES   : positive := 32;
    VECTORS : string   := "vectors.txt"
  );
end entity;

architecture sim of tb_mlp_accel is
  constant CLK_PERIOD : time := 20 ns;   -- 50 MHz, the DE10's on-board clock

  signal clk       : std_logic := '0';
  signal rst       : std_logic := '1';
  signal img_we    : std_logic := '0';
  signal img_addr  : unsigned(9 downto 0) := (others => '0');
  signal img_data  : signed(7 downto 0) := (others => '0');
  signal start     : std_logic := '0';
  signal busy      : std_logic;
  signal done      : std_logic;
  signal class_out : unsigned(3 downto 0);
  signal cycles    : unsigned(31 downto 0);
  signal logit_sel : unsigned(3 downto 0) := (others => '0');
  signal logit_out : signed(31 downto 0);
  signal finished  : boolean := false;
begin

  clk <= not clk after CLK_PERIOD / 2 when not finished;

  dut : entity work.mlp_accel
    generic map (LANES => LANES)
    port map (clk, rst, img_we, img_addr, img_data, start, busy, done,
              class_out, cycles, logit_sel, logit_out);

  stim : process
    file f          : text open read_mode is VECTORS;
    variable l      : line;
    variable n      : integer;
    variable label_v, exp_class, val : integer;
    variable exp_logits : integer_vector(0 to 9);
    variable correct, mismatches, total_cycles : natural := 0;
  begin
    wait for 5 * CLK_PERIOD;
    wait until rising_edge(clk);
    rst <= '0';

    readline(f, l);
    read(l, n);

    for img in 0 to n - 1 loop
      readline(f, l);
      read(l, label_v);
      read(l, exp_class);
      for k in 0 to 9 loop
        read(l, exp_logits(k));
      end loop;

      -- load 784 pixels, one per clock
      readline(f, l);
      for i in 0 to 783 loop
        read(l, val);
        img_we   <= '1';
        img_addr <= to_unsigned(i, 10);
        img_data <= to_signed(val, 8);
        wait until rising_edge(clk);
      end loop;
      img_we <= '0';

      start <= '1';
      wait until rising_edge(clk);
      start <= '0';
      wait until rising_edge(clk) and done = '1';

      total_cycles := total_cycles + to_integer(cycles);

      for k in 0 to 9 loop
        logit_sel <= to_unsigned(k, 4);
        wait for 1 ns;
        if to_integer(logit_out) /= exp_logits(k) then
          report "image " & integer'image(img) & " logit " & integer'image(k) & ": got "
                 & integer'image(to_integer(logit_out)) & ", expected " & integer'image(exp_logits(k))
            severity error;
          mismatches := mismatches + 1;
        end if;
      end loop;
      if to_integer(class_out) /= exp_class then
        report "image " & integer'image(img) & " class: got " & integer'image(to_integer(class_out))
               & ", expected " & integer'image(exp_class) severity error;
        mismatches := mismatches + 1;
      end if;
      if to_integer(class_out) = label_v then
        correct := correct + 1;
      end if;
      wait until rising_edge(clk);
    end loop;

    report "RESULT lanes=" & integer'image(LANES)
         & " images=" & integer'image(n)
         & " mismatches=" & integer'image(mismatches)
         & " correct=" & integer'image(correct)
         & " cycles_per_image=" & integer'image(total_cycles / n);
    finished <= true;
    wait;
  end process;

end architecture;
