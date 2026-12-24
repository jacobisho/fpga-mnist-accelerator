-- Runs the images in vectors.txt and checks all 10 logits, the class and the
-- cycle count. Any difference ends the run with a failure.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;

entity tb_core is
    generic (
        LANES : positive := 32;
        VECTORS : string := "tb/vectors.txt";
        COUNT : positive := 200
    );
end tb_core;

architecture sim of tb_core is
    signal clk : std_logic := '0';
    signal rst : std_logic := '1';
    signal we, start : std_logic := '0';
    signal waddr : unsigned(9 downto 0) := (others => '0');
    signal wdata : signed(7 downto 0) := (others => '0');
    signal busy, done, logit_valid : std_logic;
    signal digit : unsigned(3 downto 0);
    signal cycles : unsigned(15 downto 0);
    signal logit : signed(31 downto 0);
    signal finished : boolean := false;
begin
    clk <= not clk after 10 ns when not finished;

    dut : entity work.mlp_accel
        generic map (LANES => LANES)
        port map (clk, rst, we, waddr, wdata, start, busy, done, digit, cycles,
                  logit_valid, logit);

    process
        file f : text open read_mode is VECTORS;
        variable l : line;
        variable label_v, class_v, v : integer;
        variable want : integer_vector(0 to 9);
        variable got, clocks : natural;
        variable errors, correct : natural := 0;
    begin
        wait until falling_edge(clk);
        wait until falling_edge(clk);
        rst <= '0';

        -- inputs change on the falling edge
        for img in 0 to COUNT - 1 loop
            assert not endfile(f) report "vector file is too short" severity failure;
            readline(f, l);
            read(l, label_v);
            read(l, class_v);
            for k in 0 to 9 loop
                read(l, want(k));
            end loop;
            for a in 0 to 783 loop
                read(l, v);
                we <= '1';
                waddr <= to_unsigned(a, 10);
                wdata <= to_signed(v, 8);
                wait until falling_edge(clk);
            end loop;
            we <= '0';

            start <= '1';
            wait until falling_edge(clk);
            start <= '0';
            got := 0;
            clocks := 0;
            while done /= '1' loop
                wait until falling_edge(clk);
                clocks := clocks + 1;
                assert clocks < 100000 report "done never came" severity failure;
                if logit_valid = '1' then
                    assert got < 10 report "too many logits" severity failure;
                    if to_integer(logit) /= want(got) then
                        report "image " & integer'image(img) & " logit " & integer'image(got)
                            & " is " & integer'image(to_integer(logit))
                            & ", expected " & integer'image(want(got));
                        errors := errors + 1;
                    end if;
                    got := got + 1;
                end if;
            end loop;

            if got /= 10 or to_integer(digit) /= class_v or to_integer(cycles) /= clocks then
                report "image " & integer'image(img) & " wrong class, logit count or cycle count";
                errors := errors + 1;
            end if;
            if to_integer(digit) = label_v then
                correct := correct + 1;
            end if;
        end loop;

        report "lanes=" & integer'image(LANES) & " images=" & integer'image(COUNT)
            & " errors=" & integer'image(errors) & " correct=" & integer'image(correct)
            & " cycles=" & integer'image(to_integer(cycles));
        assert errors = 0 report "FAIL" severity failure;
        finished <= true;
        wait;
    end process;
end sim;
