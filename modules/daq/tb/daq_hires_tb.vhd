--------------------------------------------------------------------------------------------------------------------
-- daq_hires_tb : self-checking testbench for the HiRes_srq behaviour of daq.vhd
--
-- Checks (channel 1, HiRes trigger source = timing event, CtrlReg bit 7 = 0):
--   T1  HiRes disabled: a matching timing event must not start a capture, write the PM FIFO or raise HiRes_srq
--   T2  DAQ trigger mode on the same event must not start a HiRes capture either
--   T3  armed HiRes: exactly one HiRes_srq, 914 samples (228.5 us) after the trigger;
--       descriptor carries the trigger timestamp and the HiRes mode flag
--   T4  a second trigger while still armed (no re-arm) must be ignored
--   T5  arming and disarming without trigger must not raise HiRes_srq
--   T6  PM capture: a HiRes trigger event during PM must neither write the PM FIFO nor overwrite the PM timestamp;
--       stopping PM on a not full PM FIFO must not discard samples
--   T7  HiRes capture with short pre-trigger (PM FIFO not full): no samples discarded on stop
--
-- Sample data is a clock counting ramp, so sample spacing in clocks can be checked from the data:
--   PM: 12500 clocks; HiRes: 31 or 32 clocks, mean exactly 31.25 clocks (250 ns)
--
-- Run with tb/run_ghdl.sh
--------------------------------------------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.daq_pkg.all;

entity daq_hires_tb is
end entity daq_hires_tb;

architecture sim of daq_hires_tb is

  constant c_clk_period     : time    := 8 ns;            -- 125 MHz
  constant c_ch_num         : integer := 2;

  -- register addresses (Base_addr = 0), channel 1
  constant c_ctrl_ch1       : unsigned(15 downto 0) := x"0000";
  constant c_trig_lw_ch1    : unsigned(15 downto 0) := x"0010";
  constant c_trig_hw_ch1    : unsigned(15 downto 0) := x"0020";
  constant c_pmdat_ch1      : unsigned(15 downto 0) := x"0040";
  constant c_hires_irq_reg  : unsigned(15 downto 0) := x"0061";
  constant c_pm_words_ch1   : unsigned(15 downto 0) := x"0080";

  -- control register values
  constant c_ctrl_off       : std_logic_vector(15 downto 0) := x"0000";
  constant c_ctrl_pm        : std_logic_vector(15 downto 0) := x"0001";  -- Ena_PM
  constant c_ctrl_daq_trig  : std_logic_vector(15 downto 0) := x"0012";  -- 10us sample rate + trigger mode
  constant c_ctrl_hires     : std_logic_vector(15 downto 0) := x"0040";  -- Ena_HiRes

  constant c_trig_pattern   : std_logic_vector(31 downto 0) := x"1234_5678";
  constant c_hires_sample   : time := 250 ns;              -- mean HiRes sample period (31/32 clocks)
  constant c_hires_post_trg : time := 914 * c_hires_sample;
  constant c_pm_sample_clks : natural := 12500;         -- 100 us PM sample period in clocks
  constant c_pm_fifo_max    : natural := 1023;          -- show-ahead generic_sync_fifo holds g_size-1 words
  constant c_descr_len      : natural := 9;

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

  -- SRQ monitor
  signal hires_srq_d        : std_logic := '0';
  signal daq_srq_d          : std_logic := '0';
  signal hires_srq_cnt      : natural   := 0;
  signal daq_srq_cnt        : natural   := 0;
  signal hires_srq_time     : time      := 0 ns;

  type t_word_array is array (natural range <>) of std_logic_vector(15 downto 0);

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

  -- sample data: a free running ramp
  ramp_gen : process (clk)
  begin
    if rising_edge(clk) then
      ramp <= ramp + 1;
    end if;
  end process;
  daq_dat_i(1) <= std_logic_vector(ramp);
  daq_dat_i(2) <= not std_logic_vector(ramp);

  -- count rising edges of the SRQ lines (scu_bus_slave is edge triggered)
  srq_monitor : process (clk)
  begin
    if rising_edge(clk) then
      hires_srq_d <= HiRes_srq;
      daq_srq_d   <= daq_srq;
      if HiRes_srq = '1' and hires_srq_d = '0' then
        hires_srq_cnt  <= hires_srq_cnt + 1;
        hires_srq_time <= now;
        report "HiRes_srq edge at " & time'image(now);
      end if;
      if daq_srq = '1' and daq_srq_d = '0' then
        daq_srq_cnt <= daq_srq_cnt + 1;
        report "daq_srq edge at " & time'image(now);
      end if;
    end if;
  end process;

  stimulus : process
    variable errors      : natural := 0;
    variable t_reset     : time;
    variable t_trig      : time;
    variable t_stop      : time;
    variable dt          : time;
    variable rd          : std_logic_vector(15 downto 0);
    variable n_words     : natural;
    variable srq_before  : natural;
    variable words       : t_word_array(0 to 1100);
    variable ts_ns       : integer;
    variable last        : std_logic_vector(15 downto 0);
    variable ok          : boolean;
    variable t_arm       : time;
    variable n_expect    : integer;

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

    -- SCU bus write: address/data valid for 3 clocks, like the SCU slave macro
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

    -- SCU bus read: data sampled while Dtack is active; end of access advances FIFO reads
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

    procedure read_pm_fifo_words (n : out natural) is
      variable v : std_logic_vector(15 downto 0);
    begin
      bus_read(c_pm_words_ch1, v);
      n := to_integer(unsigned(v(9 downto 0)));
    end procedure;

    -- read n words of the PM FIFO into 'words'
    procedure read_pm_fifo (n : natural) is
      variable v : std_logic_vector(15 downto 0);
    begin
      for k in 0 to n - 1 loop
        bus_read(c_pmdat_ch1, v);
        words(k) := v;
      end loop;
    end procedure;

    -- timestamp (ns since reset) from the descriptor at the end of the n words read
    impure function descr_timestamp_ns (n : natural) return integer is
      constant b  : natural := n - c_descr_len;
      variable ts : std_logic_vector(63 downto 0);
    begin
      ts := words(b + 4) & words(b + 3) & words(b + 2) & words(b + 1);
      return to_integer(unsigned(ts(30 downto 0)));
    end function;

    -- HiRes samples words(0 to nsamp-1): every spacing 31 or 32 clocks, mean 31.25 clocks (no drift)
    procedure check_hires_spacing (nsamp : natural) is
      variable d    : natural;
      variable ok_d : boolean := true;
      variable span : natural;
      constant c_expect : real := real(nsamp - 1) * 31.25;
    begin
      for k in 1 to nsamp - 1 loop
        d := to_integer(unsigned(words(k)) - unsigned(words(k - 1)));
        if d /= 31 and d /= 32 then
          ok_d := false;
        end if;
      end loop;
      check(ok_d, "HiRes sample spacing 31/32 clocks");
      span := to_integer(unsigned(words(nsamp - 1)) - unsigned(words(0)));
      check(abs(real(span) - c_expect) <= 1.0,
            "HiRes mean sample period 250 ns (" & integer'image(nsamp) & " samples over " & integer'image(span)
            & " clocks, expected " & real'image(c_expect) & ")");
    end procedure;

    function within (a, b, tol : time) return boolean is
    begin
      return abs(a - b) <= tol;
    end function;

  begin
    nReset <= '0';
    clocks(10);
    nReset <= '1';
    t_reset := now;
    clocks(10);

    bus_write(c_trig_lw_ch1, c_trig_pattern(15 downto 0));
    bus_write(c_trig_hw_ch1, c_trig_pattern(31 downto 16));

    ------------------------------------------------------------------------------------------------
    report "T1: HiRes disabled, trigger event must be ignored";
    send_timing_event(c_trig_pattern);
    wait for 20 us;
    check(hires_srq_cnt = 0, "no HiRes_srq without Ena_HiRes");
    read_pm_fifo_words(n_words);
    check(n_words = 0, "PM FIFO untouched (words=" & integer'image(n_words) & ")");

    ------------------------------------------------------------------------------------------------
    report "T2: DAQ trigger mode on the same event must not start a HiRes capture";
    bus_write(c_ctrl_ch1, c_ctrl_daq_trig);
    wait for 5 us;
    send_timing_event(c_trig_pattern);
    wait for 20 us;
    check(hires_srq_cnt = 0, "no HiRes_srq from DAQ trigger event");
    read_pm_fifo_words(n_words);
    check(n_words = 0, "PM FIFO untouched (words=" & integer'image(n_words) & ")");
    bus_write(c_ctrl_ch1, c_ctrl_off);
    wait for 5 us;

    ------------------------------------------------------------------------------------------------
    report "T3: armed HiRes capture";
    bus_write(c_ctrl_ch1, c_ctrl_hires);
    wait for 50 us;                                         -- pre-trigger history
    send_timing_event(c_trig_pattern);
    t_trig := now;
    wait until hires_srq_cnt > 0 for 400 us;
    check(hires_srq_cnt = 1, "exactly one HiRes_srq (cnt=" & integer'image(hires_srq_cnt) & ")");
    dt := hires_srq_time - t_trig;
    check(within(dt, c_hires_post_trg, 1 us),
          "HiRes_srq " & time'image(dt) & " after trigger (expected ~" & time'image(c_hires_post_trg) & ")");

    bus_read(c_hires_irq_reg, rd);
    check(rd(0) = '1', "HiRes pending irq bit of channel 1 set");

    ------------------------------------------------------------------------------------------------
    report "T4: second trigger without re-arm must be ignored";
    wait for 10 us;
    send_timing_event(c_trig_pattern);
    wait for 300 us;
    check(hires_srq_cnt = 1, "no further HiRes_srq (cnt=" & integer'image(hires_srq_cnt) & ")");

    bus_write(c_hires_irq_reg, x"0001");                    -- clear pending bit
    bus_read(c_hires_irq_reg, rd);
    check(rd(0) = '0', "HiRes pending irq bit cleared");

    bus_write(c_ctrl_ch1, c_ctrl_off);                      -- stop: descriptor is appended
    wait for 5 us;
    check(hires_srq_cnt = 1, "no HiRes_srq on disarm after completed capture");
    read_pm_fifo_words(n_words);
    check(n_words = c_pm_fifo_max, "PM FIFO full after capture (words=" & integer'image(n_words) & ")");
    if n_words >= c_descr_len then
      read_pm_fifo(n_words);
      ts_ns := descr_timestamp_ns(n_words);
      check(within(ts_ns * 1 ns, t_trig - t_reset, 1 us),
            "descriptor timestamp = trigger time (" & integer'image(ts_ns) & " ns, trigger at "
            & integer'image((t_trig - t_reset) / 1 ns) & " ns)");
      last := words(n_words - 1);
      check(last(6) = '1' and last(5) = '0' and to_integer(unsigned(last(4 downto 0))) = 1,
            "descriptor: HiRes mode flag, channel 1 (0x" & to_hstring(last) & ")");
      check_hires_spacing(n_words - c_descr_len);
    end if;

    ------------------------------------------------------------------------------------------------
    report "T5: arm and disarm without trigger must not raise HiRes_srq";
    srq_before := hires_srq_cnt;
    bus_write(c_ctrl_ch1, c_ctrl_hires);
    wait for 20 us;
    bus_write(c_ctrl_ch1, c_ctrl_off);
    wait for 5 us;
    check(hires_srq_cnt = srq_before, "no HiRes_srq on abort (cnt=" & integer'image(hires_srq_cnt) & ")");

    ------------------------------------------------------------------------------------------------
    report "T6: HiRes trigger event during PM capture";
    srq_before := hires_srq_cnt;
    bus_write(c_ctrl_ch1, c_ctrl_pm);                       -- start PM (clears PM FIFO)
    wait for 500 us;
    send_timing_event(c_trig_pattern);
    wait for 500 us;
    t_stop := now;
    bus_write(c_ctrl_ch1, c_ctrl_off);                      -- stop PM: timestamp + descriptor
    wait for 5 us;
    check(hires_srq_cnt = srq_before, "no HiRes_srq during PM");
    read_pm_fifo_words(n_words);
    check(n_words > c_descr_len, "PM FIFO holds samples + descriptor (words=" & integer'image(n_words) & ")");
    if n_words > c_descr_len and n_words <= words'length then
      read_pm_fifo(n_words);
      ok := true;
      for k in 1 to n_words - c_descr_len - 1 loop
        if unsigned(words(k)) - unsigned(words(k - 1)) /= to_unsigned(c_pm_sample_clks, 16) then
          ok := false;
        end if;
      end loop;
      check(ok, "only 100 us PM samples in PM FIFO, no HiRes samples (" & integer'image(n_words - c_descr_len)
                & " samples)");
      -- 1 ms at 100 us sample rate => 10 (+1) samples expected
      check(n_words - c_descr_len >= 10 and n_words - c_descr_len <= 11,
            "no PM samples discarded on stop (" & integer'image(n_words - c_descr_len) & " samples, expected 10..11)");
      ts_ns := descr_timestamp_ns(n_words);
      check(within(ts_ns * 1 ns, t_stop - t_reset, 1 us),
            "PM descriptor timestamp = PM stop time (" & integer'image(ts_ns) & " ns, stop at "
            & integer'image((t_stop - t_reset) / 1 ns) & " ns)");
      last := words(n_words - 1);
      check(last(6) = '0' and last(5) = '1', "descriptor: PM mode flag (0x" & to_hstring(last) & ")");
    end if;

    ------------------------------------------------------------------------------------------------
    report "T7: HiRes capture with short pre-trigger, PM FIFO not full";
    srq_before := hires_srq_cnt;
    bus_write(c_ctrl_ch1, c_ctrl_hires);                    -- arm (clears PM FIFO)
    t_arm := now;
    wait for 5 us;
    send_timing_event(c_trig_pattern);
    t_trig := now;
    wait until hires_srq_cnt > srq_before for 400 us;
    check(hires_srq_cnt = srq_before + 1, "one HiRes_srq");
    bus_write(c_ctrl_ch1, c_ctrl_off);
    wait for 5 us;
    read_pm_fifo_words(n_words);
    -- samples = pre-trigger samples (arm .. trigger) + 914 post-trigger samples
    n_expect := (t_trig - t_arm) / c_hires_sample + 914;
    check(abs(n_words - c_descr_len - n_expect) <= 2,
          "no HiRes samples discarded on stop (" & integer'image(n_words - c_descr_len) & " samples, expected ~"
          & integer'image(n_expect) & ")");
    if n_words > c_descr_len and n_words <= words'length then
      read_pm_fifo(n_words);
      ts_ns := descr_timestamp_ns(n_words);
      check(within(ts_ns * 1 ns, t_trig - t_reset, 1 us), "descriptor timestamp = trigger time");
      last := words(n_words - 1);
      check(last(6) = '1' and last(5) = '0', "descriptor: HiRes mode flag (0x" & to_hstring(last) & ")");
      check_hires_spacing(n_words - c_descr_len);
    end if;

    ------------------------------------------------------------------------------------------------
    report "daq_srq edges seen: " & integer'image(daq_srq_cnt) & ", HiRes_srq edges seen: " & integer'image(hires_srq_cnt);
    if errors = 0 then
      report "daq_hires_tb: ALL TESTS PASSED";
    else
      report "daq_hires_tb: " & integer'image(errors) & " CHECK(S) FAILED" severity failure;
    end if;
    sim_done <= true;
    wait;
  end process;

end architecture sim;
