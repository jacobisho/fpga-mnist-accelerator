-- Selects each stored image, presses KEY0 and reads the displays. Also checks
-- that KEY3 clears them again.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;

entity tb_top is
    generic (
        LANES : positive := 32;
        VECTORS : string := "tb/vectors.txt"
    );
end tb_top;

architecture sim of tb_top is
    signal clk : std_logic := '0';
    signal key : std_logic_vector(3 downto 0) := "1111";
    signal sw : std_logic_vector(9 downto 0) := (others => '0');
    signal ledr : std_logic_vector(9 downto 0);
    signal h0, h1, h2, h3, h4, h5 : std_logic_vector(6 downto 0);
    signal finished : boolean := false;

    constant DASH : std_logic_vector(6 downto 0) := "0111111";
    type seg_t is array (0 to 15) of std_logic_vector(6 downto 0);
    constant SEG : seg_t := (
        "1000000", "1111001", "0100100", "0110000", "0011001", "0010010", "0000010", "1111000",
        "0000000", "0010000", "0001000", "0000011", "1000110", "0100001", "0000110", "0001110");

    function value (s : std_logic_vector(6 downto 0)) return integer is
    begin
        for d in SEG'range loop
            if SEG(d) = s then
                return d;
            end if;
        end loop;
        return -1;
    end function;
begin
    clk <= not clk after 10 ns when not finished;

    dut : entity work.de10_top
        generic map (LANES => LANES)
        port map (clk, key, sw, ledr, h0, h1, h2, h3, h4, h5);

    process
        file f : text open read_mode is VECTORS;
        variable l : line;
        variable label_v, class_v, shown, first : integer;
        variable errors : natural := 0;
    begin
        wait for 100 ns;
        for img in 0 to 15 loop
            readline(f, l);
            read(l, label_v);
            read(l, class_v);
            sw(3 downto 0) <= std_logic_vector(to_unsigned(img, 4));
            wait for 100 ns;
            key(0) <= '0';
            wait for 200 ns;
            key(0) <= '1';
            if ledr(9) /= '1' then
                report "image " & integer'image(img) & " did not start";
                errors := errors + 1;
            end if;
            wait until falling_edge(clk) and ledr(9) = '0' for 2 ms;
            wait for 100 ns;

            shown := 4096 * value(h5) + 256 * value(h4) + 16 * value(h3) + value(h2);
            if img = 0 then
                first := shown;
            end if;
            if ledr(9) /= '0' or value(h0) /= class_v or value(h1) /= label_v
                    or (ledr(0) = '1') /= (class_v = label_v)
                    or shown <= 784 or shown /= first then
                report "image " & integer'image(img) & " wrong outputs";
                errors := errors + 1;
            end if;
        end loop;

        key(3) <= '0';
        wait for 200 ns;
        if h0 /= DASH or h1 /= DASH or h2 /= DASH or ledr(0) /= '0' then
            report "reset did not clear the displays";
            errors := errors + 1;
        end if;

        report "top lanes=" & integer'image(LANES) & " images=16 errors=" & integer'image(errors)
            & " cycles shown=" & integer'image(first);
        assert errors = 0 report "FAIL" severity failure;
        finished <= true;
        wait;
    end process;
end sim;
