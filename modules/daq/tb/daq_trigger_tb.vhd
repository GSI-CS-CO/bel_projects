--------------------------------------------------------------------------------------------------------------------
-- daq_trigger_tb : self-checking testbench for the DAQ continuous and trigger modes of daq.vhd
--
-- Sample rate 10 us (fastest DAQ rate). A DAQ page holds 502 samples + 9 descriptor words; daq_srq is raised
-- when the inactive page is complete. Sample data is a clock counting ramp, so the data shows the sample spacing.
--
--   T1  continuous mode: page with 502 samples spaced 1250 clocks, descriptor, daq_srq
--   T2  trigger mode, timing event, delay 0: a trigger before arming is ignored, nothing is sampled before
--       the trigger, sampling starts with the first sample tick after the trigger
--   T3  trigger mode, timing event, delay 100: sampling starts 100 samples after the trigger
--   T4  trigger mode, external trigger input: a timing event is ignored, the external edge triggers
--
-- Timing of the first sample is checked via daq_srq: the 502nd sample of a page fills it (plus 9 descriptor
-- clocks), so the srq comes (delay + 501 .. delay + 502) sample periods after the trigger.
--
-- Run with tb/run_ghdl.sh
--------------------------------------------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.daq_pkg.all;

entity daq_trigger_tb is
end entity daq_trigger_tb;

architecture sim of daq_trigger_tb is

  constant c_clk_period     : time    := 8 ns;            -- 125 MHz
  constant c_ch_num         : integer := 2;

  -- register addresses (Base_addr = 0), channel 1
  constant c_ctrl_ch1       : unsigned(15 downto 0) := x"0000";
  constant c_trig_lw_ch1    : unsigned(15 downto 0) := x"0010";
  constant c_trig_hw_ch1    : unsigned(15 downto 0) := x"0020";
  constant c_trig_dly_ch1   : unsigned(15 downto 0) := x"0030";
  constant c_daqdat_ch1     : unsigned(15 downto 0) := x"0050";
  constant c_daq_irq_reg    : unsigned(15 downto 0) := x"0060";
  constant c_daq_words_ch1  : unsigned(15 downto 0) := x"0070";

  -- control register values
  constant c_ctrl_off       : std_logic_vector(15 downto 0) := x"0000";
  constant c_ctrl_cont      : std_logic_vector(15 downto 0) := x"0002";  -- 10us, continuous
  constant c_ctrl_trig_ev   : std_logic_vector(15 downto 0) := x"0012";  -- 10us, trigger mode, timing event
  constant c_ctrl_trig_ext  : std_logic_vector(15 downto 0) := x"0032";  -- 10us, trigger mode, external input

  constant c_trig_pattern   : std_logic_vector(31 downto 0) := x"1234_5678";
  constant c_sample         : time    := 10 us;
  constant c_sample_clks    : natural := 1250;
  constant c_page_samples   : natural := 502;
  constant c_descr_len      : natural := 9;
  constant c_page_words     : natural := c_page_samples + c_descr_len;  -- 511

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
  signal daq_srq_d          : std_logic := '0';
  signal hires_srq_d        : std_logic := '0';
  signal daq_srq_cnt        : natural   := 0;
  signal hires_srq_cnt      : natural   := 0;
  signal daq_srq_time       : time      := 0 ns;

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
      daq_srq_d   <= daq_srq;
      hires_srq_d <= HiRes_srq;
      if daq_srq = '1' and daq_srq_d = '0' then
        daq_srq_cnt  <= daq_srq_cnt + 1;
        daq_srq_time <= now;
        report "daq_srq edge at " & time'image(now);
      end if;
      if HiRes_srq = '1' and hires_srq_d = '0' then
        hires_srq_cnt <= hires_srq_cnt + 1;
        report "HiRes_srq edge at " & time'image(now);
      end if;
    end if;
  end process;

  stimulus : process
    variable errors      : natural := 0;
    variable t_trig      : time;
    variable rd          : std_logic_vector(15 downto 0);
    variable n_words     : natural;
    variable srq_before  : natural;
    variable words       : t_word_array(0 to c_page_words - 1);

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

    procedure ext_trigger_edge is
    begin
      wait until rising_edge(clk);
      daq_ext_trig(1) <= '1';
      clocks(10);
      daq_ext_trig(1) <= '0';
    end procedure;

    -- wait for the next daq_srq; check its time relative to t_ref for a sampling start 'delay' samples later
    procedure wait_page_srq (t_ref : time; delay : natural; msg : string) is
      constant c_min : time := (delay + c_page_samples - 1) * c_sample;
      constant c_max : time := (delay + c_page_samples) * c_sample + 1 us;
      variable dt    : time;
    begin
      srq_before := daq_srq_cnt;
      wait until daq_srq_cnt > srq_before for c_max + 1 ms;
      check(daq_srq_cnt = srq_before + 1, msg & ": daq_srq for completed page");
      if daq_srq_cnt = srq_before + 1 then
        dt := daq_srq_time - t_ref;
        check(dt >= c_min and dt <= c_max,
              msg & ": daq_srq " & time'image(dt) & " after trigger/start (expected "
              & time'image(c_min) & " .. " & time'image(c_max) & ")");
      end if;
    end procedure;

    -- read the inactive page and check samples and descriptor
    procedure check_page (ctrl : std_logic_vector(15 downto 0); dly : natural; msg : string) is
      variable v    : std_logic_vector(15 downto 0);
      variable ok   : boolean := true;
      constant b    : natural := c_page_samples;               -- descriptor start
    begin
      bus_read(c_daq_words_ch1, v);
      n_words := to_integer(unsigned(v(8 downto 0)));
      check(n_words = c_page_words, msg & ": page holds " & integer'image(n_words) & " words (expected "
                                    & integer'image(c_page_words) & ")");
      if n_words /= c_page_words then
        return;
      end if;
      for k in 0 to c_page_words - 1 loop
        bus_read(c_daqdat_ch1, v);
        words(k) := v;
      end loop;
      for k in 1 to c_page_samples - 1 loop
        if unsigned(words(k)) - unsigned(words(k - 1)) /= to_unsigned(c_sample_clks, 16) then
          ok := false;
        end if;
      end loop;
      check(ok, msg & ": " & integer'image(c_page_samples) & " samples spaced 10 us");
      check(words(b + 5) = c_trig_pattern(15 downto 0) and words(b + 6) = c_trig_pattern(31 downto 16)
            and to_integer(unsigned(words(b + 7))) = dly,
            msg & ": descriptor trigger words / delay (0x" & to_hstring(words(b + 6)) & to_hstring(words(b + 5))
            & ", " & integer'image(to_integer(unsigned(words(b + 7)))) & ")");
      check(words(b + 8) = ctrl(7 downto 0) & "100" & "00001",
            msg & ": descriptor control/mode/channel word (0x" & to_hstring(words(b + 8)) & ")");
    end procedure;

    procedure stop_daq is
    begin
      bus_write(c_ctrl_ch1, c_ctrl_off);
      bus_write(c_daq_irq_reg, x"0001");                      -- clear pending irq of channel 1
      wait for 20 us;
    end procedure;

  begin
    nReset <= '0';
    clocks(10);
    nReset <= '1';
    clocks(10);

    bus_write(c_trig_lw_ch1, c_trig_pattern(15 downto 0));
    bus_write(c_trig_hw_ch1, c_trig_pattern(31 downto 16));

    ------------------------------------------------------------------------------------------------
    report "T1: continuous mode";
    bus_write(c_trig_dly_ch1, x"0000");
    bus_write(c_ctrl_ch1, c_ctrl_cont);
    t_trig := now;
    wait_page_srq(t_trig, 0, "T1");
    bus_read(c_daq_irq_reg, rd);
    check(rd(0) = '1', "T1: DAQ pending irq bit of channel 1 set");
    check_page(c_ctrl_cont, 0, "T1");
    stop_daq;

    ------------------------------------------------------------------------------------------------
    report "T2: trigger mode, timing event, delay 0";
    send_timing_event(c_trig_pattern);                       -- before arming: must be ignored
    wait for 50 us;
    bus_write(c_trig_dly_ch1, x"0000");
    bus_write(c_ctrl_ch1, c_ctrl_trig_ev);
    wait for 200 us;                                          -- nothing must be sampled while waiting
    send_timing_event(c_trig_pattern);
    t_trig := now;
    wait_page_srq(t_trig, 0, "T2");
    check_page(c_ctrl_trig_ev, 0, "T2");
    stop_daq;

    ------------------------------------------------------------------------------------------------
    report "T3: trigger mode, timing event, delay 100 samples";
    bus_write(c_trig_dly_ch1, std_logic_vector(to_unsigned(100, 16)));
    bus_write(c_ctrl_ch1, c_ctrl_trig_ev);
    wait for 200 us;
    send_timing_event(c_trig_pattern);
    t_trig := now;
    wait_page_srq(t_trig, 100, "T3");
    check_page(c_ctrl_trig_ev, 100, "T3");
    stop_daq;

    ------------------------------------------------------------------------------------------------
    report "T4: trigger mode, external trigger input, delay 0";
    bus_write(c_trig_dly_ch1, x"0000");
    bus_write(c_ctrl_ch1, c_ctrl_trig_ext);
    wait for 100 us;
    send_timing_event(c_trig_pattern);                       -- not the selected source: must be ignored
    wait for 300 us;
    ext_trigger_edge;
    t_trig := now;
    wait_page_srq(t_trig, 0, "T4");
    check_page(c_ctrl_trig_ext, 0, "T4");
    stop_daq;

    ------------------------------------------------------------------------------------------------
    check(hires_srq_cnt = 0, "no HiRes_srq from DAQ triggers");
    report "daq_srq edges seen: " & integer'image(daq_srq_cnt);
    if errors = 0 then
      report "daq_trigger_tb: ALL TESTS PASSED";
    else
      report "daq_trigger_tb: " & integer'image(errors) & " CHECK(S) FAILED" severity failure;
    end if;
    sim_done <= true;
    wait;
  end process;

end architecture sim;
