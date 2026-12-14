-- de10_top.vhd: board demo for the Terasic DE10-Standard (Cyclone V SX).
--
--   SW[3:0]  pick one of the 16 MNIST test images baked into on-chip ROM
--   KEY[0]   classify it (copies the image into the accelerator, then starts it)
--   KEY[3]   reset
--   HEX0     predicted digit
--   HEX1     true label
--   HEX5-2   clock cycles for the inference, in hex (0x346 = 838 cycles = 16.8 us at 50 MHz)
--   LEDR[0]  prediction correct, LEDR[9] busy
--
-- Pin assignments: import the DE10-Standard settings from Terasic's System Builder
-- (or reuse the .qsf from the taillight project). Port names match Terasic's.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.mlp_weights_pkg.all;
use work.test_images_pkg.all;

entity de10_top is
  port (
    CLOCK_50 : in  std_logic;
    KEY      : in  std_logic_vector(3 downto 0);   -- active low
    SW       : in  std_logic_vector(9 downto 0);
    LEDR     : out std_logic_vector(9 downto 0);
    HEX0, HEX1, HEX2, HEX3, HEX4, HEX5 : out std_logic_vector(6 downto 0)  -- active low
  );
end entity;

architecture rtl of de10_top is
  type s8_array is array (natural range <>) of signed(7 downto 0);

  function build_images return s8_array is
    variable r : s8_array(0 to N_IMAGES * N_IN - 1);
  begin
    for i in r'range loop
      r(i) := to_signed(IMAGES(i), 8);
    end loop;
    return r;
  end function;

  constant IMG_ROM : s8_array := build_images;

  function seg7(d : unsigned(3 downto 0)) return std_logic_vector is
  begin
    case to_integer(d) is          -- gfedcba, active low
      when 0  => return "1000000";  when 1  => return "1111001";
      when 2  => return "0100100";  when 3  => return "0110000";
      when 4  => return "0011001";  when 5  => return "0010010";
      when 6  => return "0000010";  when 7  => return "1111000";
      when 8  => return "0000000";  when 9  => return "0010000";
      when 10 => return "0001000";  when 11 => return "0000011";
      when 12 => return "1000110";  when 13 => return "0100001";
      when 14 => return "0000110";  when others => return "0001110";
    end case;
  end function;

  signal rst                : std_logic;
  signal key0_q, key0_qq    : std_logic := '1';
  signal loading            : std_logic := '0';
  signal pix                : natural range 0 to N_IN := 0;
  signal sel                : natural range 0 to N_IMAGES - 1 := 0;
  signal rom_q              : signed(7 downto 0);
  signal img_we, start      : std_logic := '0';
  signal img_addr           : unsigned(9 downto 0) := (others => '0');
  signal busy, done         : std_logic;
  signal class_out          : unsigned(3 downto 0);
  signal cycles             : unsigned(31 downto 0);
  signal label_r            : unsigned(3 downto 0) := (others => '0');
  signal have_result        : std_logic := '0';
  signal logit_out          : signed(31 downto 0);
begin
  rst <= not KEY(3);

  -- Copy the selected image into the accelerator, one pixel per clock, then start it.
  load_p : process (CLOCK_50)
  begin
    if rising_edge(CLOCK_50) then
      key0_q  <= KEY(0);
      key0_qq <= key0_q;
      img_we  <= '0';
      start   <= '0';
      if pix < N_IN then
        rom_q <= IMG_ROM(sel * N_IN + pix);                 -- registered ROM read
      end if;

      if rst = '1' then
        loading     <= '0';
        have_result <= '0';
      elsif loading = '0' and busy = '0' and key0_qq = '1' and key0_q = '0' then   -- KEY0 press
        sel     <= to_integer(unsigned(SW(3 downto 0))) mod N_IMAGES;
        label_r <= to_unsigned(LABELS(to_integer(unsigned(SW(3 downto 0))) mod N_IMAGES), 4);
        pix     <= 0;
        loading <= '1';
      elsif loading = '1' then
        -- rom_q (registered this edge) and img_addr/img_we (also registered this edge)
        -- both describe pixel "pix", so they line up at the accelerator's write port.
        if pix < N_IN then
          img_we   <= '1';
          img_addr <= to_unsigned(pix, 10);
        end if;
        if pix = N_IN then
          loading <= '0';
          start   <= '1';
        else
          pix <= pix + 1;
        end if;
      end if;

      if done = '1' then
        have_result <= '1';
      end if;
    end if;
  end process;

  accel : entity work.mlp_accel
    generic map (LANES => 32)
    port map (clk => CLOCK_50, rst => rst, img_we => img_we, img_addr => img_addr,
              img_data => rom_q, start => start, busy => busy, done => done,
              class_out => class_out, cycles => cycles,
              logit_sel => (others => '0'), logit_out => logit_out);

  HEX0 <= seg7(class_out)             when have_result = '1' else "0111111";  -- "-" until run
  HEX1 <= seg7(label_r)               when have_result = '1' else "0111111";
  HEX2 <= seg7(cycles(3 downto 0));
  HEX3 <= seg7(cycles(7 downto 4));
  HEX4 <= seg7(cycles(11 downto 8));
  HEX5 <= seg7(cycles(15 downto 12));

  LEDR(0)          <= '1' when have_result = '1' and class_out = label_r else '0';
  LEDR(8 downto 1) <= (others => '0');
  LEDR(9)          <= busy or loading;
end architecture;
