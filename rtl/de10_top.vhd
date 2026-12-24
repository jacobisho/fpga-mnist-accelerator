-- Board demo for the DE10-Standard.
-- SW3-SW0 pick one of the 16 stored test images, KEY0 classifies it, KEY3 resets.
-- HEX0 shows the prediction, HEX1 the true label and HEX5-HEX2 the cycle count in hex.
-- LEDR0 is on when the prediction is right, LEDR9 while it is working.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.weights_pkg.all;
use work.images_pkg.all;

entity de10_top is
    generic (
        LANES : positive := 32
    );
    port (
        CLOCK_50 : in std_logic;
        KEY : in std_logic_vector(3 downto 0);
        SW : in std_logic_vector(9 downto 0);
        LEDR : out std_logic_vector(9 downto 0);
        HEX0 : out std_logic_vector(6 downto 0);
        HEX1 : out std_logic_vector(6 downto 0);
        HEX2 : out std_logic_vector(6 downto 0);
        HEX3 : out std_logic_vector(6 downto 0);
        HEX4 : out std_logic_vector(6 downto 0);
        HEX5 : out std_logic_vector(6 downto 0)
    );
end de10_top;

architecture rtl of de10_top is
    type rom_t is array (0 to N_IMAGES * N_IN - 1) of signed(7 downto 0);

    -- two loops so neither one is long enough to hit Quartus's loop limit
    function image_rom return rom_t is
        variable r : rom_t;
    begin
        for m in 0 to N_IMAGES - 1 loop
            for k in 0 to N_IN - 1 loop
                r(m * N_IN + k) := to_signed(IMAGES(m * N_IN + k), 8);
            end loop;
        end loop;
        return r;
    end function;

    constant ROM : rom_t := image_rom;

    -- buttons are active low and need to be synchronized to the clock
    signal k_a, k_b : std_logic_vector(3 downto 0) := "0000";
    signal k0_last : std_logic := '0';
    signal rst : std_logic;

    signal sel : natural range 0 to N_IMAGES - 1 := 0;
    signal ptr : natural range 0 to N_IN - 1 := 0;
    signal loading, we, start, busy, done : std_logic := '0';
    signal waddr : unsigned(9 downto 0);
    signal wdata : signed(7 downto 0);
    signal digit : unsigned(3 downto 0);
    signal cycles : unsigned(15 downto 0);
    signal answer : std_logic_vector(3 downto 0) := "0000";
    signal have : std_logic := '0';
    signal blank : std_logic;
begin
    process (CLOCK_50)
    begin
        if rising_edge(CLOCK_50) then
            k_a <= not KEY;
            k_b <= k_a;
            k0_last <= k_b(0);
        end if;
    end process;

    rst <= k_b(3);

    -- copy the chosen image into the accelerator, then start it
    process (CLOCK_50)
    begin
        if rising_edge(CLOCK_50) then
            -- address, data and write enable are all one clock behind ptr
            wdata <= ROM(sel * N_IN + ptr);
            waddr <= to_unsigned(ptr, 10);
            we <= loading;
            start <= '0';
            if we = '1' and waddr = N_IN - 1 then
                start <= '1';
            end if;
            if done = '1' then
                have <= '1';
            end if;

            if loading = '1' then
                if ptr = N_IN - 1 then
                    loading <= '0';
                    ptr <= 0;
                else
                    ptr <= ptr + 1;
                end if;
            elsif k_b(0) = '1' and k0_last = '0' and we = '0' and start = '0' and busy = '0' then
                sel <= to_integer(unsigned(SW(3 downto 0)));
                answer <= std_logic_vector(to_unsigned(LABELS(to_integer(unsigned(SW(3 downto 0)))), 4));
                have <= '0';
                loading <= '1';
            end if;

            if rst = '1' then
                loading <= '0';
                ptr <= 0;
                we <= '0';
                start <= '0';
                have <= '0';
            end if;
        end if;
    end process;

    accel : entity work.mlp_accel
        generic map (LANES => LANES)
        port map (clk => CLOCK_50, rst => rst, we => we, waddr => waddr, wdata => wdata,
                  start => start, busy => busy, done => done, digit => digit,
                  cycles => cycles, logit_valid => open, logit => open);

    blank <= not have;

    h0 : entity work.hex7seg port map (x => std_logic_vector(digit), dash => blank, seg => HEX0);
    h1 : entity work.hex7seg port map (x => answer, dash => blank, seg => HEX1);
    h2 : entity work.hex7seg port map (x => std_logic_vector(cycles(3 downto 0)), dash => blank, seg => HEX2);
    h3 : entity work.hex7seg port map (x => std_logic_vector(cycles(7 downto 4)), dash => blank, seg => HEX3);
    h4 : entity work.hex7seg port map (x => std_logic_vector(cycles(11 downto 8)), dash => blank, seg => HEX4);
    h5 : entity work.hex7seg port map (x => std_logic_vector(cycles(15 downto 12)), dash => blank, seg => HEX5);

    LEDR(0) <= '1' when have = '1' and std_logic_vector(digit) = answer else '0';
    LEDR(8 downto 1) <= (others => '0');
    LEDR(9) <= loading or we or start or busy;
end rtl;
