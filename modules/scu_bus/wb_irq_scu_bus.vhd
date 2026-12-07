library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;

library work;

use work.wishbone_pkg.all;
use work.wb_irq_pkg.all;
use work.scu_bus_pkg.all;
use work.scu_bus_slave_pkg.all;
use work.blackbox_config_pkg.all;

entity wb_irq_scu_bus is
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
        rear_in                : in std_logic_vector(47 downto 0);
        rear_out               : out std_logic_vector(47 downto 0);
        rear_dir               : out std_logic_vector(47 downto 0);
        frontend_plugin_select : in std_logic_vector(1 downto 0));
end entity;


architecture wb_irq_scu_bus_arch of wb_irq_scu_bus is
  signal scu_srq_active          : std_logic_vector(12 downto 0);
  signal s_is_rmt                : std_logic;
  signal scu_slave_o_from_scub   : t_wishbone_master_in;
  signal scu_slave_i_to_scub     : t_wishbone_master_out;
  signal s_scub_data             : std_logic_vector(15 downto 0);
  signal s_scub_addr             : std_logic_vector(15 downto 0);
  signal s_scub_rdnwr            : std_logic;
  signal s_nscub_ds              : std_logic;
  signal s_nscub_dtack           : std_logic;
  signal virtual_scub_srq        : std_logic;
  signal s_nscub_slave_sel       : std_logic_vector(12 downto 0);
  signal s_ntag_valid            : std_logic;
  signal s_scub_dtack            : std_logic;
  signal data_from_virtual_slave : std_logic_vector(15 downto 0);
  signal s_drv_en                : std_logic;
  signal scub_data_in_to_master  : std_logic_vector(15 downto 0);
  signal Ext_Adr_Val             : std_logic;
  signal Ext_Rd_active           : std_logic;
  signal Ext_Wr_active           : std_logic;
  signal Ext_Rd_fin              : std_logic;
  signal Ext_Wr_fin              : std_logic;
  signal ADR_from_SCUB_LA        : std_logic_vector(15 downto 0);
  signal Timing_Pattern_LA       : std_logic_vector(31 downto 0);
  signal Timing_Pattern_RCV      : std_logic;
  signal Data_from_SCUB_LA       : std_logic_vector(15 downto 0);
  signal Data_to_SCUB            : std_logic_vector(15 downto 0);
  signal Dtack_to_SCUB           : std_logic;
  signal bb_irq                  : std_logic_vector(15 downto 0);
  signal ext_nscub_dtack         : std_logic;
  signal s_scub_data_out         : std_logic_vector(15 downto 0);
  signal s_scub_data_tri_out     : std_logic;
  signal s_front_out             : std_logic_vector(75 downto 0);
  signal s_synced_request        : std_logic;
begin
  mx: scu_bus_mux
  port map(
    clk           => clk_ref_i,
    rst_n_i       => rst_n_i,
    is_rmt        => s_is_rmt,
    scu_slave_o   => scu_slave_o,
    scu_slave_i   => scu_slave_i,
    ac_output     => x"00000000",
    scu_slave_out => scu_slave_o_from_scub,
    scu_slave_in  => scu_slave_i_to_scub
  );

  scub_data_in_to_master <= data_from_virtual_slave when s_nscub_slave_sel(12) = '0' else scub_data_in;
  -- scu bus mode: passthrough, standalone mode: masked
  ext_nscub_dtack        <= nscub_dtack             when s_is_rmt = '0' else '1';

  scub_master : wb_scu_bus 
    generic map(
      g_interface_mode      => g_interface_mode,
      g_address_granularity => g_address_granularity,
      CLK_in_Hz             => 62_500_000,
      Test                  => 0,
      Time_Out_in_ns        => 350)
   port map(
     clk                => clk_sys_i,
     nrst               => rst_n_i,
     Timing_In          => tag,
     Start_Timing_Cycle => s_ntag_valid,
     slave_i            => scu_slave_i_to_scub,
     slave_o            => scu_slave_o_from_scub,
     srq_active         => scu_srq_active,
     
     SCUB_Data_Out      => s_scub_data_out,
     SCUB_Data_In       => scub_data_in_to_master,
     SCUB_Data_Tri_Out  => s_scub_data_tri_out,
     nSCUB_DS           => s_nscub_ds,
     nSCUB_Dtack        => ext_nscub_dtack and s_nscub_dtack,
     SCUB_Addr          => s_scub_addr,
     SCUB_RDnWR         => s_scub_rdnwr,
     nSCUB_SRQ_Slaves   => virtual_scub_srq & nscub_srq_slaves,
     nSCUB_Slave_Sel    => s_nscub_slave_sel,
     nSCUB_Timing_Cycle => nscub_timing_cycle,
     nSel_Ext_Data_Drv  => nsel_ext_data_drv
   );
  
  scub_irq_master: wb_irq_master
  generic map (
    g_channels => 13,
    g_round_rb => true,
    g_det_edge => true) 
  port map (
    clk_i   => clk_sys_i,
    rst_n_i => rst_n_i,
    
    -- msi if
    irq_master_o => irq_master_o,
    irq_master_i => irq_master_i,

    -- ctrl if
    ctrl_slave_o => ctrl_irq_o,
    ctrl_slave_i => ctrl_irq_i,

    -- irq lines
    irq_i        => scu_srq_active);                    

  sync_request: process(clk_sys_i, s_front_out, rst_n_i)
    variable sig_a1 : std_logic;
    variable sig_a2 : std_logic;
  begin
    if rst_n_i = '0' then
      sig_a1 := '0';
      sig_a2 := '0';
    elsif rising_edge(clk_sys_i) then
      sig_a2 := sig_a1;
      sig_a1 := s_front_out(75);
    end if;
    s_synced_request <= sig_a2;
  end process;

  scub_or_standalone: detect_backplane
  generic map (
    Clk_in_Hz      => 62_500_000,
    Time_out_in_ms => 3)
  port map (
    clk_i         => clk_sys_i,
    rst_n_i       => rst_n_i,
    trigger       => nscub_dtack,
    request       => s_synced_request,
    is_rmt        => s_is_rmt);

  s_scub_data   <= s_scub_data_out when s_scub_data_tri_out = '1' else (others => 'Z');
  s_ntag_valid  <= not tag_valid;
  s_nscub_dtack <= not s_scub_dtack;

  virtual_slave_w_blackbox : if g_en_blackbox generate
    scub_virtual_slave: scu_bus_slave
    generic map (
      Clk_in_Hz        => 125_000_000,
      Firmware_Release => 1,
      Firmware_Version => 0,
      CID_System       => 55,   -- ACO
      Intr_Enable      => b"0000_0000_0000_0001")
    port map (
      SCUB_Addr          => s_scub_addr,
      nSCUB_Timing_Cyc   => s_ntag_valid,
      SCUB_Data          => s_scub_data,
      SCUB_Data_out      => data_from_virtual_slave,
      nSCUB_Slave_Sel    => s_nscub_slave_sel(12),
      nSCUB_DS           => s_nscub_ds,
      SCUB_RDnWR         => s_scub_rdnwr,
      clk                => clk_ref_i,
      nSCUB_Reset_in     => rst_n_i,
      Data_to_SCUB       => Data_to_SCUB,
      Dtack_to_SCUB      => Dtack_to_SCUB,
      Intr_In            => bb_irq(15 downto 1),
      User_Ready         => '1',
      CID_Group          => 130,                 -- SCU4.1
      Data_from_SCUB_LA  => Data_from_SCUB_LA,   -- out,   latched data from SCU_Bus for external user functions
      ADR_from_SCUB_LA   => ADR_from_SCUB_LA,    -- out,   latched address from SCU_Bus for external user functions
      Timing_Pattern_LA  => Timing_Pattern_LA,   -- out,   latched timing pattern from SCU_Bus for external user functions
      Timing_Pattern_RCV => Timing_Pattern_RCV,  -- out,   timing pattern received
      nSCUB_Dtack_Opdrn  => open,                -- out,   for direct connect to SCU_Bus opendrain signal
                                                 --        '0' => slave give dtack to SCU master
      SCUB_Dtack         => s_scub_dtack,        -- out,   for connect via ext. open collector driver
                                                 --        '1' => slave give dtack to SCU master
      nSCUB_SRQ_Opdrn    => open,                -- out,   for direct connect to SCU_Bus opendrain signal
                                                 --        '0' => slave service request to SCU ma
      SCUB_SRQ           => virtual_scub_srq,    -- out,   for connect via ext. open collector driver
                                                 --        '1' => slave service request to SCU master
      nSel_Ext_Data_Drv  => s_drv_en,            -- out,   '0' => select the external data driver on the SCU_Bus slave
      Ext_Data_Drv_Rd    => open,                -- out,   '1' => direction of the external data driver on the
                                                 --        SCU_Bus slave is to the SCU_Bus
      Standard_Reg_Acc   => open,                -- out,   '1' => mark the access to register of this macro
      Ext_Adr_Val        => Ext_Adr_Val,                -- out,   for external user functions: '1' => "ADR_from_SCUB_LA" is valid
      Ext_Rd_active      => Ext_Rd_active,                -- out,   '1' => Rd-Cycle to external user register is active
      Ext_Rd_fin         => Ext_Rd_fin,                -- out,   marks end of read cycle, active one for one clock period
                                                 --        of clk past cycle end (no overlap)
      Ext_Rd_Fin_ovl     => open,                -- out,   marks end of read cycle, active one for one clock period
                                                 --        of clk during cycle end (overlap)
      Ext_Wr_active      => Ext_Wr_active,                -- out,   '1' => Wr-Cycle to external user register is active
      Ext_Wr_fin         => Ext_Wr_fin,                -- out,   marks end of write cycle, active high for one clock period
                                                 --        of clk past cycle end (no overlap)
      Ext_Wr_fin_ovl     => open,                -- out,   marks end of write cycle, active high for one clock period
                                                 --        of clk before write cycle finished (with overlap)
      Deb_SCUB_Reset_out => open,                -- out,   the debounced 'nSCUB_Reset_In'-signal, is active high,
                                                 --        can be used to reset
                                                 --        external macros, when 'nSCUB_Reset_In' is '0'
      nPowerup_Res       => open,                -- out,   this macro generated a power up reset
      Powerup_Done       => open                 -- out    this memory is set to one if an Powerup is done.
                                                 --        Only the SCUB-Master can clear this bit.
      );

    io_blackbox_scu: io_blackbox_embd
    generic map (
      nr_front_ios           => BB_NR_FRONT_IOS,
      nr_virt_ios            => BB_NR_VIRT_IOS,
      nr_rear_ios            => BB_NR_REAR_IOS,
      max_frontend_plugins   => BB_MAX_FRONTEND_PLUGINS,
      max_proc_plugins       => BB_MAX_PROC_PLUGINS,
      max_user_plugins       => BB_MAX_USER_PLUGINS,
      frontend_status_bits   => BB_FRONTEND_STATUS_BITS,
      frontend_sel_bits      => integer(ceil (log2(real(BB_MAX_FRONTEND_PLUGINS)))),
      proc_sel_bits          => integer(ceil (log2(real(BB_MAX_PROC_PLUGINS)))),
      user_sel_bits          => integer(ceil (log2(real(BB_MAX_USER_PLUGINS)))),
      addr_bus_width         => BB_ADDR_BUS_WIDTH,
      data_bus_width         => BB_DATA_BUS_WIDTH
    )
    port map(
      -- Common
      clock                  => clk_ref_i,
      reset                  => not rst_n_i,
      -- Frontend
      front_in               => s_is_rmt & front_in,              -- Connection to DIOB I/O
      front_out              => s_front_out,                      -- Connection to DIOB I/O
      front_dir              => open,                             -- Connection to DIOB I/O
      frontend_plugin_select => s_is_rmt & frontend_plugin_select, -- I/O plugin selection
      rear_in                => rear_in, --UIO(15 downto 0),       --Backplane input/output fed (almost) directly      to user plugin
      rear_out               => rear_out, --UIO(15 downto 0),       --Backplane input/output fed (almost) directly      to user plugin
      rear_dir               => open, --UIO(15 downto 0),       --Backplane input/output fed (almost) directly      to user plugin
      -- SCU-bus
      addr                   => ADR_from_SCUB_LA,       --(Adr_from_SCUB_LA)
      data_w                 => Data_from_SCUB_LA,   -- (Data_from_SCUB_LA)
      data_r                 => Data_to_SCUB,          --(Data_to_SCUB)

      addr_strobe            => Ext_Adr_Val, -- (Ext_Adr_Val)
      read_trg               => Ext_Rd_active, -- (Ext_Rd_active)
      write_trg              => Ext_Wr_active, -- (Ext_Wr_active)
      dtack                  => Dtack_to_SCUB, --(Dtack_to_SCUB)
      data_r_act             => open, --(Reg_rd_active)

      event_trg              => Timing_Pattern_RCV,
      event_bus              => Timing_Pattern_LA,
      irq                    => bb_irq
      );
  end generate;


   
  front_out         <= s_front_out(74 downto 0);
  is_rmt            <= s_is_rmt;
  scub_addr         <= s_scub_addr;
  scub_rdnwr        <= s_scub_rdnwr;
  nscub_ds          <= s_nscub_ds;
  nscub_slave_sel   <= s_nscub_slave_sel(11 downto 0);
  scub_data_out     <= s_scub_data_out;
  scub_data_tri_out <= s_scub_data_tri_out;
end architecture;
