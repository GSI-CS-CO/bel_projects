--------------------------------------------------------------------------------------------------------------------
-- daq_overflow_tb : self-checking testbench for DAQ page handling with a slow host (daq.vhd)
--
-- Continuous mode, 10 us sample rate. A page holds 502 samples + 9 descriptor words. daq_srq announces a
-- complete inactive page. Sample data is a clock counting ramp (consecutive samples differ by 1250).
--
--   O1  host does not read the announced page while the next page fills:
--       - no page swap while the announced page is still unread; instead reminder daq_srqs: when the next
--         page is full and every 1 ms afterwards
--       - the announced page is still intact when read late (it was wiped before)
--       - right after the host emptied it, the pending page is announced; it continues the first page
--         seamlessly, its timestamp is 502 samples after the first one
--       - the following page shows the gap (samples dropped while the host was late) in its timestamp
--       (host does not read the CRC word: swap 10..20 us after the page is empty)
--   O2  host has read only part of the announced page when the next page is full:
--       - no page swap while the page is partly read; the rest of the page is intact
--       - host reads the CRC word: pending page is announced right after it, the CRC read must not
--         take a word from the next page; the pending page continues seamlessly
--   O3  host loses the pending bit (like a read-modify-write clear of daq_irq_reg for another channel)
--       and only reads pages whose pending bit is set:
--       - the reminder sets the bit again when the next page is full, the host reads the page, the channel
--         continues (it stalled without reminder); no reminders while no page waits
--
-- Run with tb/run_ghdl.sh
--------------------------------------------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.daq_pkg.all;

entity daq_overflow_tb is
end entity daq_overflow_tb;

architecture sim of daq_overflow_tb is

  constant c_clk_period     : time    := 8 ns;            -- 125 MHz
  constant c_ch_num         : integer := 2;

  -- register addresses (Base_addr = 0), channel 1
  constant c_ctrl_ch1       : unsigned(15 downto 0) := x"0000";
  constant c_daqdat_ch1     : unsigned(15 downto 0) := x"0050";
  constant c_daq_irq_reg    : unsigned(15 downto 0) := x"0060";
  constant c_daq_words_ch1  : unsigned(15 downto 0) := x"0070";

  constant c_ctrl_off       : std_logic_vector(15 downto 0) := x"0000";
  constant c_ctrl_cont      : std_logic_vector(15 downto 0) := x"0002";  -- 10us, continuous

  constant c_sample         : time    := 10 us;
  constant c_sample_clks    : natural := 1250;
  constant c_page_samples   : natural := 502;
  constant c_descr_len      : natural := 9;
  constant c_page_words     : natural := c_page_samples + c_descr_len;  -- 511
  constant c_page_time      : time    := c_page_samples * c_sample;      -- 5.02 ms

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

  signal daq_srq_d          : std_logic := '0';
  signal daq_srq_cnt        : natural   := 0;
  signal daq_srq_time       : time      := 0 ns;

  type t_word_array is array (natural range <>) of std_logic_vector(15 downto 0);

  -- summary of a page read by the testbench
  type t_page is record
    ok         : boolean;                         -- 511 words, samples spaced 1250 clocks, descriptor word 8 ok
    first      : unsigned(15 downto 0);           -- first sample
    last       : unsigned(15 downto 0);           -- last sample
    ts_ns      : integer;                         -- descriptor timestamp (ns since reset, 31 bit)
  end record;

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

  srq_monitor : process (clk)
  begin
    if rising_edge(clk) then
      daq_srq_d <= daq_srq;
      if daq_srq = '1' and daq_srq_d = '0' then
        daq_srq_cnt  <= daq_srq_cnt + 1;
        daq_srq_time <= now;
        report "daq_srq edge at " & time'image(now);
      end if;
    end if;
  end process;

  stimulus : process
    variable errors      : natural := 0;
    variable t_ref       : time;
    variable cnt0        : natural;
    variable n_words     : natural;
    variable rd          : std_logic_vector(15 downto 0);
    variable words       : t_word_array(0 to c_page_words - 1);
    variable p1, p2, p3  : t_page;
    variable d_ns        : integer;
    variable d_t         : time;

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

    procedure read_words_count (n : out natural) is
      variable v : std_logic_vector(15 downto 0);
    begin
      bus_read(c_daq_words_ch1, v);
      n := to_integer(unsigned(v(8 downto 0)));
    end procedure;

    -- read words(first .. first+n-1) from the DAQ FIFO of channel 1
    procedure read_daq (first, n : natural) is
      variable v : std_logic_vector(15 downto 0);
    begin
      for k in first to first + n - 1 loop
        bus_read(c_daqdat_ch1, v);
        words(k) := v;
      end loop;
    end procedure;

    -- evaluate words(0 .. 510) as one page
    procedure eval_page (p : out t_page; msg : string) is
      constant b  : natural := c_page_samples;
      variable ok : boolean := true;
      variable ts : std_logic_vector(63 downto 0);
    begin
      for k in 1 to c_page_samples - 1 loop
        if unsigned(words(k)) - unsigned(words(k - 1)) /= to_unsigned(c_sample_clks, 16) then
          ok := false;
        end if;
      end loop;
      check(ok, msg & ": 502 samples spaced 10 us");
      check(words(b + 8) = c_ctrl_cont(7 downto 0) & "100" & "00001",
            msg & ": descriptor control/mode/channel word (0x" & to_hstring(words(b + 8)) & ")");
      ok := ok and words(b + 8) = c_ctrl_cont(7 downto 0) & "100" & "00001";
      ts      := words(b + 4) & words(b + 3) & words(b + 2) & words(b + 1);
      p.ok    := ok;
      p.first := unsigned(words(0));
      p.last  := unsigned(words(c_page_samples - 1));
      p.ts_ns := to_integer(unsigned(ts(30 downto 0)));
    end procedure;

    -- read a complete announced page
    procedure read_page (p : out t_page; msg : string) is
    begin
      read_words_count(n_words);
      check(n_words = c_page_words, msg & ": page holds " & integer'image(n_words) & " words (expected 511)");
      read_daq(0, c_page_words);
      eval_page(p, msg);
    end procedure;

    -- wait for the next daq_srq at most 'tmo'
    procedure wait_srq (tmo : time; msg : string) is
    begin
      cnt0 := daq_srq_cnt;
      wait until daq_srq_cnt > cnt0 for tmo;
      check(daq_srq_cnt = cnt0 + 1, msg);
    end procedure;

    procedure restart_daq is
    begin
      bus_write(c_ctrl_ch1, c_ctrl_off);
      bus_write(c_daq_irq_reg, x"0001");
      wait for 20 us;
      bus_write(c_ctrl_ch1, c_ctrl_cont);
      t_ref := now;
    end procedure;

  begin
    nReset <= '0';
    clocks(10);
    nReset <= '1';
    clocks(10);

    ------------------------------------------------------------------------------------------------
    report "O1: host does not read the announced page while the next one fills";
    restart_daq;
    wait_srq(c_page_time + 100 us, "O1: daq_srq for page 1");
    -- do not read; page 2 is full after another 5.02 ms
    t_ref := daq_srq_time;
    wait_srq(c_page_time + 100 us, "O1: reminder daq_srq when page 2 is full");
    d_t := daq_srq_time - t_ref;
    check(d_t >= c_page_time - 20 us and d_t <= c_page_time + 20 us,
          "O1: 1st reminder one page time after page 1 (" & time'image(d_t) & ")");
    t_ref := daq_srq_time;
    wait_srq(1 ms + 20 us, "O1: next reminder daq_srq");
    d_t := daq_srq_time - t_ref;
    check(d_t <= 1 ms + 20 us, "O1: reminder repeated within 1 ms (" & time'image(d_t) & ")");
    read_words_count(n_words);
    check(n_words = c_page_words, "O1: no page swap while page 1 is unread (still " & integer'image(n_words)
                                  & " words of page 1)");
    read_page(p1, "O1 page 1 (read late)");
    -- page 1 now empty: pending page 2 must be announced immediately
    wait_srq(50 us, "O1: daq_srq for pending page 2 right after page 1 was emptied");
    read_page(p2, "O1 page 2");
    check(p2.first - p1.last = to_unsigned(c_sample_clks, 16),
          "O1: page 2 continues page 1 seamlessly (first-last = " & integer'image(to_integer(p2.first - p1.last)) & ")");
    d_ns := p2.ts_ns - p1.ts_ns;
    check(abs(d_ns - c_page_time / 1 ns) <= 1000,
          "O1: page 2 timestamp 502 samples after page 1 (" & integer'image(d_ns) & " ns)");
    wait_srq(c_page_time + 100 us, "O1: daq_srq for page 3");
    read_page(p3, "O1 page 3");
    d_ns := p3.ts_ns - p2.ts_ns;
    check(d_ns > c_page_time / 1 ns + 1000,
          "O1: dropped samples visible as timestamp gap page 2 -> 3 (" & integer'image(d_ns) & " ns > "
          & integer'image(c_page_time / 1 ns) & " ns)");
    check((p3.ts_ns - p2.ts_ns) mod (c_sample / 1 ns) <= 100 or (p3.ts_ns - p2.ts_ns) mod (c_sample / 1 ns) >= 9900,
          "O1: gap is a whole number of samples");

    ------------------------------------------------------------------------------------------------
    report "O2: host has read only part of the announced page when the next one is full";
    restart_daq;
    wait_srq(c_page_time + 100 us, "O2: daq_srq for page 1");
    read_daq(0, 100);                                          -- first 100 words only
    wait for c_page_time + 1 ms;                              -- page 2 is full meanwhile
    read_words_count(n_words);
    check(n_words = c_page_words - 100, "O2: rest of page 1 still there (" & integer'image(n_words)
                                        & " words, expected 411)");
    read_daq(100, c_page_words - 100);
    eval_page(p1, "O2 page 1 (read in two parts)");
    wait for 9 us;                                            -- hosts get >= 10 us for the CRC read
    read_words_count(n_words);
    check(n_words = 0, "O2: no swap before the CRC word was read (9 us, " & integer'image(n_words) & " words)");
    bus_read(c_daqdat_ch1, rd);                               -- CRC word
    wait_srq(2 us, "O2: daq_srq for pending page 2 right after the CRC read");
    read_page(p2, "O2 page 2");
    check(p2.first - p1.last = to_unsigned(c_sample_clks, 16),
          "O2: page 2 continues page 1 seamlessly (first-last = " & integer'image(to_integer(p2.first - p1.last)) & ")");

    ------------------------------------------------------------------------------------------------
    report "O3: host loses the pending bit of the announced page";
    restart_daq;
    wait_srq(c_page_time + 100 us, "O3: daq_srq for page 1");
    bus_write(c_daq_irq_reg, x"0001");                        -- pending bit lost, page 1 not read
    bus_read(c_daq_irq_reg, rd);
    check(rd(0) = '0', "O3: pending bit cleared without reading page 1");
    -- host polls the pending bit only
    t_ref := now;
    loop
      wait for 100 us;
      bus_read(c_daq_irq_reg, rd);
      exit when rd(0) = '1' or now - t_ref > c_page_time + 2 ms;
    end loop;
    check(rd(0) = '1', "O3: reminder set the pending bit again (" & time'image(now - t_ref) & " after clear)");
    bus_write(c_daq_irq_reg, x"0001");                        -- host: test and clear, then read
    read_page(p1, "O3 page 1");
    bus_read(c_daqdat_ch1, rd);                               -- CRC
    wait_srq(2 us, "O3: daq_srq for page 2 after page 1 was read");
    bus_write(c_daq_irq_reg, x"0001");
    read_page(p2, "O3 page 2");
    bus_read(c_daqdat_ch1, rd);                               -- CRC
    check(p2.first - p1.last = to_unsigned(c_sample_clks, 16),
          "O3: channel continues, page 2 follows page 1 seamlessly");
    cnt0 := daq_srq_cnt;
    wait for 3 ms;                                            -- page 3 still filling, nothing waits
    check(daq_srq_cnt = cnt0, "O3: no reminder while no page waits");
    bus_read(c_daq_irq_reg, rd);
    check(rd(0) = '0', "O3: no pending bit while no page waits");

    ------------------------------------------------------------------------------------------------
    bus_write(c_ctrl_ch1, c_ctrl_off);
    report "daq_srq edges seen: " & integer'image(daq_srq_cnt);
    if errors = 0 then
      report "daq_overflow_tb: ALL TESTS PASSED";
    else
      report "daq_overflow_tb: " & integer'image(errors) & " CHECK(S) FAILED" severity failure;
    end if;
    sim_done <= true;
    wait;
  end process;

end architecture sim;
