--------------------------------------------------------------------------------------------------------------------
-- daq_irqreg_tb : self-checking testbench for the pending interrupt registers of daq.vhd
--                 (daq_irq_reg 0x60, HiRes_irq_reg 0x61, one bit per channel)
--
-- A pending bit belongs to the data of the current run of its channel; a new run must not inherit it:
--   R1  DAQ: bits of ch1 and ch2 set by completed pages, kept over a stop (page still readable);
--       restarting ch1 clears only the ch1 bit
--   R2  HiRes: bits of ch1 and ch2 set by completed captures; re-arming ch1 clears only the ch1 bit
--   R3  HiRes bit of ch1 is cleared by starting PM on ch1 (PM start clears the shared PM FIFO)
--   R4  writing 1 still clears a bit (write-1-to-clear) and leaves the other bits alone
--
-- Run with tb/run_ghdl.sh
--------------------------------------------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.daq_pkg.all;

entity daq_irqreg_tb is
end entity daq_irqreg_tb;

architecture sim of daq_irqreg_tb is

  constant c_clk_period     : time    := 8 ns;            -- 125 MHz
  constant c_ch_num         : integer := 2;

  -- register addresses (Base_addr = 0); channel n at +n-1
  constant c_ctrl_ch1       : unsigned(15 downto 0) := x"0000";
  constant c_ctrl_ch2       : unsigned(15 downto 0) := x"0001";
  constant c_trig_lw_ch1    : unsigned(15 downto 0) := x"0010";
  constant c_trig_lw_ch2    : unsigned(15 downto 0) := x"0011";
  constant c_trig_hw_ch1    : unsigned(15 downto 0) := x"0020";
  constant c_trig_hw_ch2    : unsigned(15 downto 0) := x"0021";
  constant c_daq_irq_reg    : unsigned(15 downto 0) := x"0060";
  constant c_hires_irq_reg  : unsigned(15 downto 0) := x"0061";

  constant c_ctrl_off       : std_logic_vector(15 downto 0) := x"0000";
  constant c_ctrl_pm        : std_logic_vector(15 downto 0) := x"0001";  -- Ena_PM
  constant c_ctrl_cont      : std_logic_vector(15 downto 0) := x"0002";  -- 10us, continuous
  constant c_ctrl_hires     : std_logic_vector(15 downto 0) := x"0040";  -- Ena_HiRes, timing event trigger

  constant c_trig_pattern   : std_logic_vector(31 downto 0) := x"1234_5678";
  constant c_page_time      : time    := 502 * 10 us;
  constant c_hires_time     : time    := 914 * 250 ns;

  signal clk                : std_logic := '0';
  signal nReset             : std_logic := '0';
  signal sim_done           : boolean   := false;

  signal Adr_from_SCUB_LA   : std_logic_vector(15 downto 0) := (others => '0');
  signal Data_from_SCUB_LA  : std_logic_vector(15 downto 0) := (others => '0');
  signal Ext_Adr_Val        : std_logic := '0';
  signal Ext_Rd_active      : std_logic := '0';
  signal Ext_Wr_active      : std_logic := '0';
  signal user_rd_active     : std_logic;
  signal Rd_Port            : std_logic_vector(15 downto 0);
  signal Dtack              : std_logic;
  signal daq_srq            : std_logic;
  signal HiRes_srq          : std_logic;
  signal Timing_Pattern_LA  : std_logic_vector(31 downto 0) := (others => '0');
  signal Timing_Pattern_RCV : std_logic := '0';
  signal daq_dat_i          : t_daq_dat(1 to c_ch_num);
  signal daq_ext_trig       : t_daq_ctl(1 to c_ch_num) := (others => '0');

  signal ramp               : unsigned(15 downto 0) := (others => '0');

begin

  clk <= not clk after c_clk_period / 2 when not sim_done else '0';

  dut : entity work.daq
    generic map (
      Base_addr          => x"0000",
      CLK_sys_in_Hz      => 125_000_000,
      ch_num             => c_ch_num)
    port map (
      Adr_from_SCUB_LA   => Adr_from_SCUB_LA,
      Data_from_SCUB_LA  => Data_from_SCUB_LA,
      Ext_Adr_Val        => Ext_Adr_Val,
      Ext_Rd_active      => Ext_Rd_active,
      Ext_Wr_active      => Ext_Wr_active,
      clk_i              => clk,
      nReset             => nReset,
      diob_extension_id  => x"0005",
      user_rd_active     => user_rd_active,
      Rd_Port            => Rd_Port,
      Dtack              => Dtack,
      daq_srq            => daq_srq,
      HiRes_srq          => HiRes_srq,
      Timing_Pattern_LA  => Timing_Pattern_LA,
      Timing_Pattern_RCV => Timing_Pattern_RCV,
      daq_dat_i          => daq_dat_i,
      daq_ext_trig       => daq_ext_trig);

  ramp_gen : process (clk)
  begin
    if rising_edge(clk) then
      ramp <= ramp + 1;
    end if;
  end process;
  daq_dat_i(1) <= std_logic_vector(ramp);
  daq_dat_i(2) <= not std_logic_vector(ramp);

  stimulus : process
    variable errors : natural := 0;
    variable rd     : std_logic_vector(15 downto 0);

    procedure check (cond : boolean; msg : string) is
    begin
      if cond then
        report "  PASS: " & msg;
      else
        report "  FAIL: " & msg severity error;
        errors := errors + 1;
      end if;
    end procedure;

    procedure clocks (n : natural) is
    begin
      for k in 1 to n loop
        wait until rising_edge(clk);
      end loop;
    end procedure;

    procedure bus_write (adr : unsigned(15 downto 0); dat : std_logic_vector(15 downto 0)) is
    begin
      wait until rising_edge(clk);
      Adr_from_SCUB_LA  <= std_logic_vector(adr);
      Data_from_SCUB_LA <= dat;
      Ext_Adr_Val       <= '1';
      Ext_Wr_active     <= '1';
      clocks(3);
      Ext_Adr_Val       <= '0';
      Ext_Wr_active     <= '0';
      clocks(2);
    end procedure;

    procedure bus_read (adr : unsigned(15 downto 0); dat : out std_logic_vector(15 downto 0)) is
    begin
      wait until rising_edge(clk);
      Adr_from_SCUB_LA <= std_logic_vector(adr);
      Ext_Adr_Val      <= '1';
      Ext_Rd_active    <= '1';
      clocks(3);
      wait for 1 ns;
      assert Dtack = '1' report "no Dtack on read of 0x" & to_hstring(adr) severity error;
      dat := Rd_Port;
      Ext_Adr_Val      <= '0';
      Ext_Rd_active    <= '0';
      clocks(2);
    end procedure;

    procedure send_timing_event (pattern : std_logic_vector(31 downto 0)) is
    begin
      wait until rising_edge(clk);
      Timing_Pattern_LA  <= pattern;
      Timing_Pattern_RCV <= '1';
      wait until rising_edge(clk);
      Timing_Pattern_RCV <= '0';
    end procedure;

    -- check bits 1..0 (ch2, ch1) of a pending register
    procedure check_bits (adr : unsigned(15 downto 0); exp : std_logic_vector(1 downto 0); msg : string) is
      variable v : std_logic_vector(15 downto 0);
    begin
      bus_read(adr, v);
      check(v(1 downto 0) = exp, msg & " (ch2,ch1 = " & to_string(v(1 downto 0)) & ", expected "
                                 & to_string(exp) & ")");
    end procedure;

  begin
    nReset <= '0';
    clocks(10);
    nReset <= '1';
    clocks(10);

    bus_write(c_trig_lw_ch1, c_trig_pattern(15 downto 0));
    bus_write(c_trig_hw_ch1, c_trig_pattern(31 downto 16));
    bus_write(c_trig_lw_ch2, c_trig_pattern(15 downto 0));
    bus_write(c_trig_hw_ch2, c_trig_pattern(31 downto 16));

    ------------------------------------------------------------------------------------------------
    report "R1: DAQ pending bits and channel restart";
    bus_write(c_ctrl_ch1, c_ctrl_cont);
    bus_write(c_ctrl_ch2, c_ctrl_cont);
    wait for c_page_time + 50 us;
    check_bits(c_daq_irq_reg, "11", "R1: DAQ bits of ch1 and ch2 set by completed pages");
    bus_write(c_ctrl_ch1, c_ctrl_off);
    wait for 20 us;
    check_bits(c_daq_irq_reg, "11", "R1: DAQ bit of ch1 kept over stop (page still readable)");
    bus_write(c_ctrl_ch1, c_ctrl_cont);                       -- restart ch1
    check_bits(c_daq_irq_reg, "10", "R1: restart of ch1 clears only the DAQ bit of ch1");
    bus_write(c_ctrl_ch1, c_ctrl_off);
    bus_write(c_ctrl_ch2, c_ctrl_off);

    ------------------------------------------------------------------------------------------------
    report "R4: write-1-to-clear";
    bus_write(c_daq_irq_reg, x"0002");
    check_bits(c_daq_irq_reg, "00", "R4: writing 1 clears the DAQ bit of ch2");

    ------------------------------------------------------------------------------------------------
    report "R2: HiRes pending bits and re-arming";
    bus_write(c_ctrl_ch1, c_ctrl_hires);
    bus_write(c_ctrl_ch2, c_ctrl_hires);
    wait for 20 us;
    send_timing_event(c_trig_pattern);
    wait for c_hires_time + 20 us;
    check_bits(c_hires_irq_reg, "11", "R2: HiRes bits of ch1 and ch2 set by completed captures");
    bus_write(c_ctrl_ch1, c_ctrl_off);                        -- disarm both (data readable now)
    bus_write(c_ctrl_ch2, c_ctrl_off);
    check_bits(c_hires_irq_reg, "11", "R2: HiRes bits kept over disarm");
    bus_write(c_ctrl_ch1, c_ctrl_hires);                      -- re-arm ch1
    check_bits(c_hires_irq_reg, "10", "R2: re-arming ch1 clears only the HiRes bit of ch1");
    bus_write(c_ctrl_ch1, c_ctrl_off);

    ------------------------------------------------------------------------------------------------
    report "R3: HiRes pending bit and PM start";
    bus_write(c_hires_irq_reg, x"0003");
    check_bits(c_hires_irq_reg, "00", "R4: writing 1 clears HiRes bits");
    bus_write(c_ctrl_ch1, c_ctrl_hires);
    wait for 20 us;
    send_timing_event(c_trig_pattern);
    wait for c_hires_time + 20 us;
    bus_write(c_ctrl_ch1, c_ctrl_off);
    check_bits(c_hires_irq_reg, "01", "R3: HiRes bit of ch1 set by completed capture");
    bus_write(c_ctrl_ch1, c_ctrl_pm);                         -- PM start clears the PM FIFO
    check_bits(c_hires_irq_reg, "00", "R3: PM start on ch1 clears the HiRes bit of ch1");
    bus_write(c_ctrl_ch1, c_ctrl_off);

    ------------------------------------------------------------------------------------------------
    if errors = 0 then
      report "daq_irqreg_tb: ALL TESTS PASSED";
    else
      report "daq_irqreg_tb: " & integer'image(errors) & " CHECK(S) FAILED" severity failure;
    end if;
    sim_done <= true;
    wait;
  end process;

end architecture sim;
