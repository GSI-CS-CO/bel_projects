-- cocotb toplevel for the Etherbone path into the ECA, as in monster:
--   WR fabric (Ethernet frames) -> eb_ethernet_slave -> xwb_sdb_crossbar (registered, like top_bar)
--   -> eca_tap -> eca_wb_event -> wr_eca
-- Crossbar masters: 0 = Etherbone, 1 = host port (tap_ctrl_*, the testbench). Slaves: 0 = ECA event input
-- at 0x7FFFFFF0, 1 = eca_tap control registers at 0x00001000, both in the crossbar's SDB, so Etherbone tools
-- (eb-ls, eb-mon) find the tap as on hardware.
-- The tap is fed with the ECA's own time (a_time_o), as in monster.
-- Records are flattened, GHDL's VPI cannot reach record ports.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.wishbone_pkg.all;
use work.wr_fabric_pkg.all;
use work.etherbone_pkg.all;
use work.eca_pkg.all;   -- re-exports the eca_internals_pkg types
use work.eca_tap_auto_pkg.all;

entity cocotb_eca_eb is
  generic (
    g_log_table_size : natural := 8
  );
  port (
    clk_sys_i    : in  std_logic;
    clk_ref_i    : in  std_logic;
    rst_n_i      : in  std_logic;

    -- WR fabric sink: Ethernet frames towards the Etherbone slave (16 bit, clk_sys)
    snk_cyc_i    : in  std_logic;
    snk_stb_i    : in  std_logic;
    snk_adr_i    : in  std_logic_vector(1 downto 0);
    snk_sel_i    : in  std_logic_vector(1 downto 0);
    snk_dat_i    : in  std_logic_vector(15 downto 0);
    snk_ack_o    : out std_logic;
    snk_stall_o  : out std_logic;
    snk_err_o    : out std_logic;

    -- WR fabric source: Etherbone replies (acked by the wrapper, visible for monitors)
    src_cyc_o    : out std_logic;
    src_stb_o    : out std_logic;
    src_adr_o    : out std_logic_vector(1 downto 0);
    src_dat_o    : out std_logic_vector(15 downto 0);

    -- host port into the crossbar (crossbar master 1); the tap registers are at 0x00001000
    tap_ctrl_cyc_i   : in  std_logic;
    tap_ctrl_stb_i   : in  std_logic;
    tap_ctrl_we_i    : in  std_logic;
    tap_ctrl_adr_i   : in  std_logic_vector(31 downto 0);
    tap_ctrl_dat_i   : in  std_logic_vector(31 downto 0);
    tap_ctrl_dat_o   : out std_logic_vector(31 downto 0);
    tap_ctrl_ack_o   : out std_logic;
    tap_ctrl_err_o   : out std_logic;
    tap_ctrl_stall_o : out std_logic;

    -- Etherbone slave configuration space (own MAC at 0x10/0x14, IP at 0x18, port at 0x1C)
    eb_cfg_cyc_i     : in  std_logic;
    eb_cfg_stb_i     : in  std_logic;
    eb_cfg_we_i      : in  std_logic;
    eb_cfg_adr_i     : in  std_logic_vector(31 downto 0);
    eb_cfg_dat_i     : in  std_logic_vector(31 downto 0);
    eb_cfg_dat_o     : out std_logic_vector(31 downto 0);
    eb_cfg_ack_o     : out std_logic;
    eb_cfg_err_o     : out std_logic;
    eb_cfg_stall_o   : out std_logic;

    -- ECA control registers
    eca_ctrl_cyc_i   : in  std_logic;
    eca_ctrl_stb_i   : in  std_logic;
    eca_ctrl_we_i    : in  std_logic;
    eca_ctrl_adr_i   : in  std_logic_vector(31 downto 0);
    eca_ctrl_dat_i   : in  std_logic_vector(31 downto 0);
    eca_ctrl_dat_o   : out std_logic_vector(31 downto 0);
    eca_ctrl_ack_o   : out std_logic;
    eca_ctrl_err_o   : out std_logic;
    eca_ctrl_stall_o : out std_logic;

    -- passive view of the event bus at the tap input (after the crossbar)
    bus_cyc_o    : out std_logic;
    bus_stb_o    : out std_logic;
    bus_we_o     : out std_logic;
    bus_dat_o    : out std_logic_vector(31 downto 0);
    bus_ack_o    : out std_logic;
    bus_err_o    : out std_logic;
    bus_stall_o  : out std_logic;

    -- eca_wb_event output stream into the ECA (clk_ref); taken when stb = '1' and stall = '0'
    eca_stb_o    : out std_logic;
    eca_stall_o  : out std_logic;
    eca_event_o  : out std_logic_vector(63 downto 0);
    eca_param_o  : out std_logic_vector(63 downto 0);
    eca_tef_o    : out std_logic_vector(31 downto 0);
    eca_time_o   : out std_logic_vector(63 downto 0);

    time_o       : out std_logic_vector(63 downto 0);   -- ECA time = tap time (ns, clk_ref)
    act_valid_o  : out std_logic
  );
end entity;

architecture rtl of cocotb_eca_eb is
  constant c_channel_types : t_nat_array(0 downto 0) := (0 => c_linux);

  -- crossbar: one master (Etherbone), the ECA event input at its fixed address, as in monster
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
  constant c_tap_addr : t_wishbone_address := x"00001000";
  constant c_layout   : t_sdb_record_array(1 downto 0) :=
    (0 => f_sdb_embed_device(c_eca_event_sdb, x"7FFFFFF0"),
     1 => f_sdb_embed_device(c_eca_tap_ctrl_sdb, c_tap_addr));
  constant c_sdb_addr : t_wishbone_address := x"00000000";

  signal s_snk_i    : t_wrf_sink_in;
  signal s_snk_o    : t_wrf_sink_out;
  signal s_src_o    : t_wrf_source_out;
  signal s_src_i    : t_wrf_source_in;
  signal r_src_ack  : std_logic := '0';
  signal s_eb_m_o   : t_wishbone_master_out;
  signal s_eb_m_i   : t_wishbone_master_in;
  signal s_xm_in    : t_wishbone_slave_in_array(1 downto 0);
  signal s_xm_out   : t_wishbone_slave_out_array(1 downto 0);
  signal s_xs_out   : t_wishbone_master_out_array(1 downto 0);
  signal s_xs_in    : t_wishbone_master_in_array(1 downto 0);
  signal s_cfg_i    : t_wishbone_slave_in;
  signal s_cfg_o    : t_wishbone_slave_out;
  signal s_tap_out  : t_wishbone_master_out;
  signal s_eca_o    : t_wishbone_master_in;
  signal s_tctl_i   : t_wishbone_slave_in;
  signal s_ectl_i   : t_wishbone_slave_in;
  signal s_ectl_o   : t_wishbone_slave_out;
  signal s_streams  : t_stream_array(1 downto 0);
  signal s_stalls   : std_logic_vector(1 downto 0);
  signal s_channels : t_channel_array(c_channel_types'range);
  signal s_ch_stall : std_logic_vector(c_channel_types'range) := (others => '0');
  signal s_irq_i    : t_wishbone_master_in := cc_dummy_master_in;
  signal s_irq_o    : t_wishbone_master_out;
  signal r_tai      : unsigned(39 downto 0) := to_unsigned(1000, 40);
  signal r_cycles   : unsigned(27 downto 0) := (others => '0');
  signal s_time     : t_time;
begin

  -- fabric
  s_snk_i.cyc <= snk_cyc_i;
  s_snk_i.stb <= snk_stb_i;
  s_snk_i.we  <= '1';
  s_snk_i.adr <= snk_adr_i;
  s_snk_i.sel <= snk_sel_i;
  s_snk_i.dat <= snk_dat_i;
  snk_ack_o   <= s_snk_o.ack;
  snk_stall_o <= s_snk_o.stall;
  snk_err_o   <= s_snk_o.err;

  -- replies: never stalled, acked one clock later
  process(clk_sys_i)
  begin
    if rising_edge(clk_sys_i) then
      r_src_ack <= s_src_o.cyc and s_src_o.stb;
    end if;
  end process;
  s_src_i   <= (ack => r_src_ack, stall => '0', err => '0', rty => '0');
  src_cyc_o <= s_src_o.cyc;
  src_stb_o <= s_src_o.stb;
  src_adr_o <= s_src_o.adr;
  src_dat_o <= s_src_o.dat;

  ebs : eb_ethernet_slave
    generic map(
      g_sdb_address => x"00000000" & c_sdb_addr)
    port map(
      clk_i       => clk_sys_i,
      nRst_i      => rst_n_i,
      snk_i       => s_snk_i,
      snk_o       => s_snk_o,
      src_o       => s_src_o,
      src_i       => s_src_i,
      cfg_slave_o => s_cfg_o,
      cfg_slave_i => s_cfg_i,
      master_o    => s_eb_m_o,
      master_i    => s_eb_m_i);

  s_cfg_i.cyc <= eb_cfg_cyc_i;
  s_cfg_i.stb <= eb_cfg_stb_i;
  s_cfg_i.we  <= eb_cfg_we_i;
  s_cfg_i.adr <= eb_cfg_adr_i;
  s_cfg_i.sel <= (others => '1');
  s_cfg_i.dat <= eb_cfg_dat_i;
  eb_cfg_dat_o   <= s_cfg_o.dat;
  eb_cfg_ack_o   <= s_cfg_o.ack;
  eb_cfg_err_o   <= s_cfg_o.err;
  eb_cfg_stall_o <= s_cfg_o.stall;

  s_xm_in(0) <= s_eb_m_o;
  s_eb_m_i   <= s_xm_out(0);

  top_bar : xwb_sdb_crossbar
    generic map(
      g_num_masters => 2,
      g_num_slaves  => 2,
      g_registered  => true,
      g_wraparound  => true,
      g_sdb_wb_mode => PIPELINED,
      g_verbose     => false,
      g_layout      => c_layout,
      g_sdb_addr    => c_sdb_addr)
    port map(
      clk_sys_i => clk_sys_i,
      rst_n_i   => rst_n_i,
      slave_i   => s_xm_in,
      slave_o   => s_xm_out,
      master_i  => s_xs_in,
      master_o  => s_xs_out);

  -- passive bus view at the tap input
  bus_cyc_o   <= s_xs_out(0).cyc;
  bus_stb_o   <= s_xs_out(0).stb;
  bus_we_o    <= s_xs_out(0).we;
  bus_dat_o   <= s_xs_out(0).dat;
  bus_ack_o   <= s_xs_in(0).ack;
  bus_err_o   <= s_xs_in(0).err;
  bus_stall_o <= s_xs_in(0).stall;

  s_tctl_i.cyc <= tap_ctrl_cyc_i;
  s_tctl_i.stb <= tap_ctrl_stb_i;
  s_tctl_i.we  <= tap_ctrl_we_i;
  s_tctl_i.adr <= tap_ctrl_adr_i;
  s_tctl_i.sel <= (others => '1');
  s_tctl_i.dat <= tap_ctrl_dat_i;
  -- host port: crossbar master 1
  s_xm_in(1)       <= s_tctl_i;
  tap_ctrl_dat_o   <= s_xm_out(1).dat;
  tap_ctrl_ack_o   <= s_xm_out(1).ack;
  tap_ctrl_err_o   <= s_xm_out(1).err;
  tap_ctrl_stall_o <= s_xm_out(1).stall;

  ecatap : entity work.eca_tap
    port map(
      clk_sys_i   => clk_sys_i,
      rst_sys_n_i => rst_n_i,
      clk_ref_i   => clk_ref_i,
      rst_ref_n_i => rst_n_i,
      time_ref_i  => s_time,
      ctrl_o      => s_xs_in(1),
      ctrl_i      => s_xs_out(1),
      tap_out_o   => s_tap_out,
      tap_out_i   => s_eca_o,
      tap_in_o    => s_xs_in(0),
      tap_in_i    => s_xs_out(0));

  ecawb : eca_wb_event
    port map(
      w_clk_i    => clk_sys_i,
      w_rst_n_i  => rst_n_i,
      w_slave_i  => s_tap_out,
      w_slave_o  => s_eca_o,
      e_clk_i    => clk_ref_i,
      e_rst_n_i  => rst_n_i,
      e_stream_o => s_streams(0),
      e_stall_i  => s_stalls(0));

  s_streams(1).stb   <= '0';
  s_streams(1).event <= (others => '0');
  s_streams(1).param <= (others => '0');
  s_streams(1).tef   <= (others => '0');
  s_streams(1).time  <= (others => '0');

  wrtime : process(clk_ref_i)
  begin
    if rising_edge(clk_ref_i) then
      if r_cycles = 124999999 then
        r_cycles <= (others => '0');
        r_tai    <= r_tai + 1;
      else
        r_cycles <= r_cycles + 1;
      end if;
    end if;
  end process;

  s_ectl_i.cyc <= eca_ctrl_cyc_i;
  s_ectl_i.stb <= eca_ctrl_stb_i;
  s_ectl_i.we  <= eca_ctrl_we_i;
  s_ectl_i.adr <= eca_ctrl_adr_i;
  s_ectl_i.sel <= (others => '1');
  s_ectl_i.dat <= eca_ctrl_dat_i;
  eca_ctrl_dat_o   <= s_ectl_o.dat;
  eca_ctrl_ack_o   <= s_ectl_o.ack;
  eca_ctrl_err_o   <= s_ectl_o.err;
  eca_ctrl_stall_o <= s_ectl_o.stall;

  eca : wr_eca
    generic map(
      g_channel_types  => c_channel_types,
      g_num_streams    => 2,
      g_num_ios        => 8,
      g_log_table_size => g_log_table_size,
      g_log_queue_size => 8)
    port map(
      c_clk_i     => clk_sys_i,
      c_rst_n_i   => rst_n_i,
      c_slave_i   => s_ectl_i,
      c_slave_o   => s_ectl_o,
      a_clk_i     => clk_ref_i,
      a_rst_n_i   => rst_n_i,
      a_tai_i     => std_logic_vector(r_tai),
      a_cycles_i  => std_logic_vector(r_cycles),
      a_time_o    => s_time,
      a_stream_i  => s_streams,
      a_stall_o   => s_stalls,
      a_stall_i   => s_ch_stall,
      a_channel_o => s_channels,
      a_io_o      => open,
      i_clk_i     => clk_sys_i,
      i_rst_n_i   => rst_n_i,
      i_master_i  => s_irq_i,
      i_master_o  => s_irq_o);

  eca_stb_o   <= s_streams(0).stb;
  eca_stall_o <= s_stalls(0);
  eca_event_o <= s_streams(0).event;
  eca_param_o <= s_streams(0).param;
  eca_tef_o   <= s_streams(0).tef;
  eca_time_o  <= s_streams(0).time;
  time_o      <= s_time;
  act_valid_o <= s_channels(0).valid;

end architecture;
