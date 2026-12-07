library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library work;
use work.wishbone_pkg.all;


package scu_bus_pkg is

component wb_scu_bus is

  generic(
    g_interface_mode       : t_wishbone_interface_mode      := CLASSIC;
    g_address_granularity  : t_wishbone_address_granularity := WORD;
    CLK_in_Hz              : INTEGER                        := 100000000;
    Time_Out_in_ns         : INTEGER                        := 250;
    dly_multicast_dt_in_ns : INTEGER                        := 200;
    Sel_dly_in_ns          : INTEGER                        := 30;        -- delay to the I/O pins is not included
    Sel_release_in_ns      : INTEGER                        := 30;        -- delay to the I/O pins is not included
    D_Valid_to_DS_in_ns    : INTEGER                        := 30;        -- delay to the I/O pins is not included
    Timing_str_in_ns       : INTEGER                        := 80;        -- delay to the I/O pins is not included
    Test                   : INTEGER RANGE 0 TO 1           := 0
  );

  port(
  
    -- Wishbone
    slave_i                            : in  t_wishbone_slave_in;
    slave_o                            : out t_wishbone_slave_out;
    
    srq_active                         : out std_logic_vector(12 downto 0);    -- vector of slave service requests

    clk                                : IN STD_LOGIC;
    nrst                               : IN STD_LOGIC;
    
    Timing_In                          : in std_logic_vector(31 downto 0) := (others => '0');
    Start_Timing_Cycle                 : in std_logic := '0';

    SCUB_Data_Out                      : out std_logic_vector(15 downto 0);
    SCUB_Data_In                       : in std_logic_vector(15 downto 0);
    SCUB_Data_Tri_Out                  : out std_logic;
    nSCUB_DS                           : OUT    STD_LOGIC;                      -- SCU_Bus Data Strobe, low active.
    nSCUB_Dtack                        : IN     STD_LOGIC;                      -- SCU_Bus Data Acknowledge, low active.
    SCUB_Addr                          : OUT    STD_LOGIC_VECTOR(15 DOWNTO 0);  -- Address Bus of SCU_Bus
    SCUB_RDnWR                         : OUT    STD_LOGIC;                      -- Read/Write Signal of SCU_Bus. Read is active high.
    -- Direction seen from this marco.
    nSCUB_SRQ_Slaves                   : IN     STD_LOGIC_VECTOR(12 DOWNTO 0);  -- Input of service requests up to 12 SCU_Bus slaves, active low.
    nSCUB_Slave_Sel                    : OUT    STD_LOGIC_VECTOR(12 DOWNTO 0);  -- Output select one or more of 12 SCU_Bus slaves, active low.
    nSCUB_Timing_Cycle                 : OUT    STD_LOGIC;                      -- Strobe to signal a timing cycle on SCU_Bus, active low.
    nSel_Ext_Data_Drv                  : OUT    STD_LOGIC                       -- select for external data transceiver to the SCU_Bus, active low.

    );
end component;

component wb_irq_scu_bus is
  generic (
    g_interface_mode      : t_wishbone_interface_mode       := PIPELINED;
    g_address_granularity : t_wishbone_address_granularity  := BYTE;
    g_en_blackbox         : boolean := false;
    clk_in_hz             : integer := 62_500_000;
    time_out_in_ns        : integer := 250;
    test                  : integer range 0 to 1 := 0);
  port (
    clk_sys_i              : std_logic;
    clk_ref_i              : std_logic;
    rst_n_i                : std_logic;

    tag                    : in std_logic_vector(31 downto 0);
    tag_valid              : in std_logic;

    irq_master_o           : out t_wishbone_master_out;
    irq_master_i           : in t_wishbone_master_in;

    ctrl_irq_o             : out t_wishbone_slave_out;
    ctrl_irq_i             : in t_wishbone_slave_in;


    scu_slave_o            : buffer t_wishbone_slave_out;
    scu_slave_i            : in t_wishbone_slave_in;

    scub_data_out          : out std_logic_vector(15 downto 0);
    scub_data_in           : in std_logic_vector(15 downto 0);
    scub_data_tri_out      : out std_logic;
    nscub_ds               : out std_logic;
    nscub_dtack            : in std_logic;
    scub_addr              : out std_logic_vector(15 downto 0);
    scub_rdnwr             : out std_logic;
    nscub_srq_slaves       : in std_logic_vector(11 downto 0);
    nscub_slave_sel        : out std_logic_vector(11 downto 0);
    nscub_timing_cycle     : out std_logic;
    nsel_ext_data_drv      : out std_logic;
    is_rmt                 : out std_logic;
    front_in               : in std_logic_vector(74 downto 0);
    front_out              : out std_logic_vector(74 downto 0);
    front_dir              : out std_logic_vector(74 downto 0);
    frontend_plugin_select : in std_logic_vector(1 downto 0);
    rear_in                : in std_logic_vector(47 downto 0);
    rear_out               : out std_logic_vector(47 downto 0);
    rear_dir               : out std_logic_vector(47 downto 0)
);
end component;

component scu_bus_slave_v2r1
generic	(
  CLK_in_Hz        : integer;
  Firmware_Release : integer;
  Firmware_Version : integer;
  Hardware_Release : integer;
  Hardware_Version : integer;
  Intr_Edge_Trig   : std_logic_vector(14 downto 0);
  Intr_Enable      : std_logic_vector(14 downto 0);
  Intr_Level_Neg   : std_logic_vector(14 downto 0);
  Slave_ID         : integer
);
port (
  nSCUB_Timing_Cyc   : in std_logic;
  nSCUB_Slave_Sel    : in std_logic;
  nSCUB_DS           : in std_logic;
  SCUB_RDnWR         : in std_logic;
  clk                : in std_logic;
  nReset             : in std_logic;
  Dtack_to_SCUB      : in std_logic;
  User_Ready         : in std_logic;
  Data_to_SCUB       : in std_logic_vector(15 downto 0);
  Intr_In            : in std_logic_vector(15 downto 1);
  SCUB_Addr          : in std_logic_vector(15 downto 0);
  SCUB_Data          : inout std_logic_vector(15 downto 0);
  Timing_Pattern_RCV : out std_logic;
  nSCUB_Dtack_Opdrn  : out std_logic;
  SCUB_Dtack         : out std_logic;
  nSCUB_SRQ_Opdrn    : out std_logic;
  SCUB_SRQ           : out std_logic;
  nSel_Ext_Data_Drv  : out std_logic;
  Ext_Data_Drv_Rd    : out std_logic;
  Standard_Reg_Acc   : out std_logic;
  Ext_Adr_Val        : out std_logic;
  Ext_Rd_active      : out std_logic;
  Ext_Rd_fin         : out std_logic;
  Ext_Rd_Fin_ovl     : out std_logic;
  Ext_Wr_active      : out std_logic;
  Ext_Wr_fin         : out std_logic;
  Ext_Wr_fin_ovl     : out std_logic;
  nPowerup_Res       : out std_logic;
  ADR_from_SCUB_LA   : out std_logic_vector(15 downto 0);
  Data_from_SCUB_LA  : out std_logic_vector(15 downto 0);
  Timing_Pattern_LA  : out std_logic_vector(31 downto 0)
  );
end component;

component SCU_Slave_FG_V2R2 is
generic	(
  sys_clk_in_hz : natural := 100_000_000;
  base_addr     : natural := 16#100#
);
port (
  fg_clk            : in  std_logic;                              -- attention, fg_clk is 8.192 Mhz
  ext_clk           : in  std_logic;                              --
  sys_clk           : in  std_logic;                              -- should be the same clk, used by SCU_Bus_Slave
  ADR_from_SCUB_LA  : in  std_logic_vector(15 DOWNTO 0);          -- latched address from SCU_Bus
  Ext_Adr_Val       : in  std_logic;                              -- '1' => "ADR_from_SCUB_LA" is valid
  Ext_Rd_active     : in  std_logic;                              -- '1' => Rd-Cycle is active
  Ext_Rd_fin        : in  std_logic;                              -- marks end of read cycle, active one for one clock period of sys_clk
  Ext_Wr_active     : in  std_logic;                              -- '1' => Wr-Cycle is active
  Ext_Wr_fin        : in  std_logic;                              -- marks end of write cycle, active one for one clock period of sys_clk
  Data_from_SCUB_LA : in  std_logic_vector(15 DOWNTO 0);          -- latched data from SCU_Bus
  nPowerup_Res      : in  std_logic;                              -- '0' => the FPGA make a powerup
  nStartSignal      : in  std_logic;                              -- '0' => started FG if broadcast_en = '1'
  Data_to_SCUB      : out std_logic_vector(15 DOWNTO 0);          -- connect read sources to SCUB-Macro
  Dtack_to_SCUB     : out std_logic;                              -- connect Dtack to SCUB-Macro
  dreq              : out std_logic;                              -- data request interrupt for new SW3
  read_cycle_act    : out std_logic;                              -- this macro has data for the SCU-Bus
  sw_out            : out std_logic_vector(31 downto 0);          --
  new_data_strobe   : out std_logic;                              -- sw_out changed
  data_point_strobe : out std_logic                               -- data point reached
);
end component;

constant c_scu_bus_master : t_sdb_device := (
   abi_class     => x"0000", -- undocumented device
   abi_ver_major => x"02",
   abi_ver_minor => x"01",
   wbd_endian    => c_sdb_endian_big,
   wbd_width     => x"2", -- 8/16/32-bit port granularity
   sdb_component => (
   addr_first    => x"0000000000000000",
   addr_last     => x"00000000003fffff",
   product => (
   vendor_id     => x"0000000000000651", -- GSI
   device_id     => x"9602eb6f",
   version       => x"00000001",
   date          => x"20120720",
   name          => "SCU-BUS-Master     ")));

constant c_scu_irq_ctrl_sdb : t_sdb_device := (
    abi_class     => x"0000", -- undocumented device
    abi_ver_major => x"01",
    abi_ver_minor => x"01",
    wbd_endian    => c_sdb_endian_big,
    wbd_width     => x"7", -- 8/16/32-bit port granularity
    sdb_component => (
    addr_first    => x"0000000000000000",
    addr_last     => x"00000000000000ff",
    product => (
    vendor_id     => x"0000000000000651", -- GSI
    device_id     => x"9602eb70",
    version       => x"00000001",
    date          => x"20140528",
    name          => "IRQ_MASTER_CTRL    ")));

component detect_backplane is
  generic (
    Clk_in_Hz      : integer;
    Time_out_in_ms : integer
  );
  port (
    clk_i         : in std_logic;
    rst_n_i       : in std_logic;
    trigger       : in std_logic;
    request       : in std_logic;
    is_rmt        : out std_logic
  );
end component;

component scu_bus_mux is
  port (
        clk                 : in std_logic;
        rst_n_i             : in std_logic;
        is_rmt              : in std_logic;
        scu_slave_o         : buffer t_wishbone_slave_out;
        scu_slave_i         : in t_wishbone_slave_in;
        ac_output           : in std_logic_vector(31 downto 0);

        scu_slave_out       : in t_wishbone_slave_out;
        scu_slave_in        : out t_wishbone_slave_in
       );
end component;

--  +============================================================================================================================+
--  |                                                       component                                                            |
--  +============================================================================================================================+
component io_blackbox_embd
generic(
  nr_front_ios         : integer; -- range 0 to 256 : =256;
  nr_virt_ios          : integer; -- range 0 to 96;
  nr_rear_ios          : integer; -- range 0 to 16;
  max_frontend_plugins : integer; --
  max_proc_plugins     : integer;
  max_user_plugins     : integer;
  frontend_status_bits : integer;
  frontend_sel_bits    : integer;
  proc_sel_bits        : integer;
  user_sel_bits        : integer;
  addr_bus_width       : integer;
  data_bus_width       : integer
	);
port(
  -- Common
  clock                  : in    std_logic;
  reset                  : in    std_logic;
  -- Frontend
  front_in               : in  std_logic_vector(nr_front_ios-1 downto 0); -- Connection to DIOB I/O
  front_out              : out  std_logic_vector(nr_front_ios-1 downto 0); -- Connection to DIOB I/O
  front_dir              : out  std_logic_vector(nr_front_ios-1 downto 0); -- Connection to DIOB I/O
  frontend_plugin_select : in     std_logic_vector(frontend_sel_bits-1 downto 0); --I/O plugin selection
  rear_in                : in  std_logic_vector(nr_rear_ios-1 downto 0); --Backplane input/output fed (almost) directly        to user plugin
  rear_out               : out  std_logic_vector(nr_rear_ios-1 downto 0); --Backplane input/output fed (almost) directly        to user plugin
  rear_dir               : out  std_logic_vector(nr_rear_ios-1 downto 0); --Backplane input/output fed (almost) directly        to user plugin
  -- SCU-bus
  addr                   : in std_logic_vector(addr_bus_width-1 downto 0);   --(Adr_from_SCUB_LA)
  data_w                 : in std_logic_vector(data_bus_width-1 downto 0);   -- (Data_from_SCUB_LA)
  data_r                 : out std_logic_vector(data_bus_width-1 downto 0);  --(Data_to_SCUB)

  addr_strobe            : in std_logic; -- (Ext_Adr_Val)
  read_trg               : in std_logic; -- (Ext_Rd_active)
  write_trg              : in std_logic; -- (Ext_Wr_active)

  dtack                  : out std_logic; --(Dtack_to_SCUB)
  data_r_act             : out std_logic; --(Reg_rd_active)

  event_trg              : in std_logic;
  event_bus              : in std_logic_vector(31 downto 0);
  irq                    : out std_logic_vector(15 downto 0)
  );
end component io_blackbox_embd;

end package;
