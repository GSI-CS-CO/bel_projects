-- cocotb toplevel for eca_tap: the real eca_tap (+ eca_tap_auto, wb_skidpad) in front of the real
-- ECA event input eca_wb_event. GHDL's VPI cannot reach record ports, so every WB record is flattened.
-- The time FIFO inside eca_tap is whatever generic_async_fifo is analysed (stub or real, see Makefile).
-- g_running_time = false: the tap sees time_ref_i (constant from the testbench).
-- g_running_time = true:  the tap sees a counter starting at time_ref_i at reset, +8 ns per clk_ref,
--                         like eca_wr_time's ns output in monster.
-- g_xbar = false: event master 1 (ev_*) drives the tap directly, ev2_* is unused.
-- g_xbar = true:  ev_* and ev2_* are two masters on the real xwb_sdb_crossbar, registered like top_bar in
--                 monster, with the ECA event input (through the tap) at its fixed address 0x7FFFFFF0.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.wishbone_pkg.all;
use work.eca_internals_pkg.all;

entity cocotb_eca_tap is
  generic (
    g_running_time : boolean := false;
    g_xbar         : boolean := false
  );
  port (
    clk_sys_i    : in  std_logic;
    clk_ref_i    : in  std_logic;
    rst_n_i      : in  std_logic;
    time_ref_i   : in  std_logic_vector(63 downto 0);
    time_o       : out std_logic_vector(63 downto 0);   -- time the tap is fed with (clk_ref domain)

    -- event bus: master side of the tap (what top_bar would drive)
    ev_cyc_i     : in  std_logic;
    ev_stb_i     : in  std_logic;
    ev_we_i      : in  std_logic;
    ev_dat_i     : in  std_logic_vector(31 downto 0);
    ev_ack_o     : out std_logic;
    ev_err_o     : out std_logic;
    ev_stall_o   : out std_logic;

    -- second event master, only with g_xbar
    ev2_cyc_i    : in  std_logic := '0';
    ev2_stb_i    : in  std_logic := '0';
    ev2_we_i     : in  std_logic := '0';
    ev2_dat_i    : in  std_logic_vector(31 downto 0) := (others => '0');
    ev2_ack_o    : out std_logic;
    ev2_err_o    : out std_logic;
    ev2_stall_o  : out std_logic;

    -- tap control/status registers
    ctrl_cyc_i   : in  std_logic;
    ctrl_stb_i   : in  std_logic;
    ctrl_we_i    : in  std_logic;
    ctrl_adr_i   : in  std_logic_vector(31 downto 0);
    ctrl_dat_i   : in  std_logic_vector(31 downto 0);
    ctrl_dat_o   : out std_logic_vector(31 downto 0);
    ctrl_ack_o   : out std_logic;
    ctrl_err_o   : out std_logic;
    ctrl_stall_o : out std_logic;

    -- ECA message output (clk_ref domain). A message is taken when stb = '1' and stall = '0'
    eca_stall_i  : in  std_logic;
    eca_stb_o    : out std_logic;
    eca_event_o  : out std_logic_vector(63 downto 0);
    eca_param_o  : out std_logic_vector(63 downto 0);
    eca_tef_o    : out std_logic_vector(31 downto 0);
    eca_time_o   : out std_logic_vector(63 downto 0);

    tap_cyc_o    : out std_logic     -- CYC as seen by the tap (after the crossbar)
  );
end entity;

architecture rtl of cocotb_eca_tap is
  -- same record as c_eca_event_sdb in wr-cores eca_pkg (not used directly, eca_pkg pulls in the whole ECA)
  constant c_eca_event_sdb : t_sdb_device := (
    abi_class     => x"0000",
    abi_ver_major => x"02",
    abi_ver_minor => x"00",
    wbd_endian    => c_sdb_endian_big,
    wbd_width     => x"4",
    sdb_component => (
    addr_first    => x"0000000000000000",
    addr_last     => x"0000000000000003",
    product => (
    vendor_id     => x"0000000000000651",
    device_id     => x"8752bf45",
    version       => x"00000001",
    date          => x"20130204",
    name          => "ECA_UNIT:EVENTS_IN ")));
  constant c_eca_event_addr : t_wishbone_address := x"7FFFFFF0";
  constant c_layout : t_sdb_record_array(0 downto 0) :=
    (0 => f_sdb_embed_device(c_eca_event_sdb, c_eca_event_addr));

  signal s_m_in     : t_wishbone_slave_in_array(1 downto 0);
  signal s_m_out    : t_wishbone_slave_out_array(1 downto 0);
  signal s_x_out    : t_wishbone_master_out_array(0 downto 0);
  signal s_x_in     : t_wishbone_master_in_array(0 downto 0);
  signal s_ev_in    : t_wishbone_slave_in;
  signal s_ev_in_o  : t_wishbone_slave_out;
  signal s_tap_out  : t_wishbone_master_out;
  signal s_eca_o    : t_wishbone_master_in;
  signal s_ctrl_i   : t_wishbone_slave_in;
  signal s_ctrl_o   : t_wishbone_slave_out;
  signal s_stream   : t_stream;
  signal r_time     : unsigned(63 downto 0) := (others => '0');
  signal s_time     : std_logic_vector(63 downto 0);
begin

  running : if g_running_time generate
    process(clk_ref_i)
    begin
      if rising_edge(clk_ref_i) then
        if rst_n_i = '0' then
          r_time <= unsigned(time_ref_i);
        else
          r_time <= r_time + 8;
        end if;
      end if;
    end process;
    s_time <= std_logic_vector(r_time);
  end generate;

  fixed : if not g_running_time generate
    s_time <= time_ref_i;
  end generate;

  time_o <= s_time;

  s_m_in(0).cyc <= ev_cyc_i;
  s_m_in(0).stb <= ev_stb_i;
  s_m_in(0).we  <= ev_we_i;
  s_m_in(0).adr <= c_eca_event_addr;
  s_m_in(0).sel <= (others => '1');
  s_m_in(0).dat <= ev_dat_i;
  s_m_in(1).cyc <= ev2_cyc_i;
  s_m_in(1).stb <= ev2_stb_i;
  s_m_in(1).we  <= ev2_we_i;
  s_m_in(1).adr <= c_eca_event_addr;
  s_m_in(1).sel <= (others => '1');
  s_m_in(1).dat <= ev2_dat_i;
  ev_ack_o    <= s_m_out(0).ack;
  ev_err_o    <= s_m_out(0).err;
  ev_stall_o  <= s_m_out(0).stall;
  ev2_ack_o   <= s_m_out(1).ack;
  ev2_err_o   <= s_m_out(1).err;
  ev2_stall_o <= s_m_out(1).stall;

  direct : if not g_xbar generate
    s_ev_in    <= s_m_in(0);
    s_m_out(0) <= s_ev_in_o;
    s_m_out(1) <= (ack => '0', err => '0', rty => '0', stall => '1', dat => (others => '0'));
  end generate;

  xbar : if g_xbar generate
    top_bar : xwb_sdb_crossbar
      generic map(
        g_num_masters => 2,
        g_num_slaves  => 1,
        g_registered  => true,
        g_wraparound  => true,
        g_sdb_wb_mode => PIPELINED,
        g_verbose     => false,
        g_layout      => c_layout,
        g_sdb_addr    => x"00000000")
      port map(
        clk_sys_i => clk_sys_i,
        rst_n_i   => rst_n_i,
        slave_i   => s_m_in,
        slave_o   => s_m_out,
        master_i  => s_x_in,
        master_o  => s_x_out);
    s_ev_in   <= s_x_out(0);
    s_x_in(0) <= s_ev_in_o;
  end generate;

  -- slave side of the event bus (what the tap sees), for monitors
  tap_cyc_o <= s_ev_in.cyc;

  s_ctrl_i.cyc <= ctrl_cyc_i;
  s_ctrl_i.stb <= ctrl_stb_i;
  s_ctrl_i.we  <= ctrl_we_i;
  s_ctrl_i.adr <= ctrl_adr_i;
  s_ctrl_i.sel <= (others => '1');
  s_ctrl_i.dat <= ctrl_dat_i;
  ctrl_dat_o   <= s_ctrl_o.dat;
  ctrl_ack_o   <= s_ctrl_o.ack;
  ctrl_err_o   <= s_ctrl_o.err;
  ctrl_stall_o <= s_ctrl_o.stall;

  dut : entity work.eca_tap
    port map (
      clk_sys_i   => clk_sys_i,
      rst_sys_n_i => rst_n_i,
      clk_ref_i   => clk_ref_i,
      rst_ref_n_i => rst_n_i,
      time_ref_i  => s_time,
      ctrl_o      => s_ctrl_o,
      ctrl_i      => s_ctrl_i,
      tap_out_o   => s_tap_out,
      tap_out_i   => s_eca_o,
      tap_in_o    => s_ev_in_o,
      tap_in_i    => s_ev_in);

  eca : entity work.eca_wb_event
    port map (
      w_clk_i    => clk_sys_i,
      w_rst_n_i  => rst_n_i,
      w_slave_i  => s_tap_out,
      w_slave_o  => s_eca_o,
      e_clk_i    => clk_ref_i,
      e_rst_n_i  => rst_n_i,
      e_stream_o => s_stream,
      e_stall_i  => eca_stall_i);

  eca_stb_o   <= s_stream.stb;
  eca_event_o <= s_stream.event;
  eca_param_o <= s_stream.param;
  eca_tef_o   <= s_stream.tef;
  eca_time_o  <= s_stream.time;

end architecture;
