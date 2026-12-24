-- Hex to 7 segment, active low, seg(0) is a. dash shows only the middle bar.
library ieee;
use ieee.std_logic_1164.all;

entity hex7seg is
    port (
        x : in std_logic_vector(3 downto 0);
        dash : in std_logic;
        seg : out std_logic_vector(6 downto 0)
    );
end hex7seg;

architecture rtl of hex7seg is
    signal s : std_logic_vector(6 downto 0);
begin
    with x select s <=
        "1000000" when "0000",
        "1111001" when "0001",
        "0100100" when "0010",
        "0110000" when "0011",
        "0011001" when "0100",
        "0010010" when "0101",
        "0000010" when "0110",
        "1111000" when "0111",
        "0000000" when "1000",
        "0010000" when "1001",
        "0001000" when "1010",
        "0000011" when "1011",
        "1000110" when "1100",
        "0100001" when "1101",
        "0000110" when "1110",
        "0001110" when others;
    seg <= "0111111" when dash = '1' else s;
end rtl;
