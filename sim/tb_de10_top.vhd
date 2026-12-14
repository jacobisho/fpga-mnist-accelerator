-- tb_de10_top.vhd: presses KEY0 for each of the 16 demo images and checks HEX0
-- shows the class the Python model predicts.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;

entity tb_de10_top is
  generic (VECTORS : string := "vectors.txt");
end entity;

architecture sim of tb_de10_top is
  signal clk      : std_logic := '0';
  signal key      : std_logic_vector(3 downto 0) := "0111";   -- KEY3 held = reset
  signal sw       : std_logic_vector(9 downto 0) := (others => '0');
  signal ledr     : std_logic_vector(9 downto 0);
  signal h0, h1, h2, h3, h4, h5 : std_logic_vector(6 downto 0);
  signal finished : boolean := false;

  type seg_table is array (0 to 9) of std_logic_vector(6 downto 0);
  constant SEG : seg_table := ("1000000", "1111001", "0100100", "0110000", "0011001",
                               "0010010", "0000010", "1111000", "0000000", "0010000");
begin
  clk <= not clk after 10 ns when not finished;

  dut : entity work.de10_top
    port map (CLOCK_50 => clk, KEY => key, SW => sw, LEDR => ledr,
              HEX0 => h0, HEX1 => h1, HEX2 => h2, HEX3 => h3, HEX4 => h4, HEX5 => h5);

  stim : process
    file f : text open read_mode is VECTORS;
    variable l : line;
    variable n, lbl, cls : integer;
    variable errors : natural := 0;
  begin
    wait for 100 ns;
    key(3) <= '1';
    readline(f, l);
    for img in 0 to 15 loop
      readline(f, l); read(l, lbl); read(l, cls);
      readline(f, l);                                   -- skip pixels
      sw(3 downto 0) <= std_logic_vector(to_unsigned(img, 4));
      wait for 100 ns;
      key(0) <= '0'; wait for 200 ns; key(0) <= '1';    -- press KEY0
      wait for 40 us;                                   -- 784 load + 838 compute cycles = 32 us
      if h0 /= SEG(cls) or h1 /= SEG(lbl) or (ledr(0) = '1') /= (cls = lbl) then
        report "image " & integer'image(img) & " wrong display" severity error;
        errors := errors + 1;
      end if;
    end loop;
    report "RESULT de10_top images=16 errors=" & integer'image(errors);
    finished <= true;
    wait;
  end process;
end architecture;
