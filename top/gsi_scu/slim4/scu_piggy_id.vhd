library ieee;
use ieee.std_logic_1164.all;

entity scu_piggy_id is
  port(
    ext_id_i       : in    std_logic_vector(3 downto 0);
    ext_ch_io      : inout std_logic_vector(21 downto 0);
    core_clk_25m_i : in    std_logic;
    lvds_oen_i     : in    std_logic_vector(2 downto 0);
    lvds_term_i    : in    std_logic_vector(2 downto 0);
    lvds_o_led_i   : in    std_logic_vector(2 downto 0);
    lvds_i_led_i   : in    std_logic_vector(2 downto 0);
    wr2_led_pps_i        : in std_logic;
    wr2_led2_red_i       : in std_logic;
    wr2_led2_green_i     : in std_logic;
    wr2_led2_blue_i      : in std_logic;
    wr2_sfp2_mod0_i      : in std_logic;
    wr2_sfp2_mod1_i      : in std_logic;
    wr2_sfp2_mod2_i      : in std_logic;
    piggy_onewire_splz_i : in std_logic;
    wr2_ndac_cs1_i       : in std_logic;
    wr2_ndac_sclk_i      : in std_logic;
    wr2_ndac_din_i       : in std_logic;
    sfp2_tx_los_i        : in std_logic;
    sfp2_tx_fault_i      : in std_logic;
    sfp2_tx_disable_i    : in std_logic;
    sfp2_rate_sel_i      : in std_logic;
    wr2_ndac_cs2_i       : in std_logic
  );
end entity scu_piggy_id;

architecture rtl of scu_piggy_id is
begin
  piggy_id_mapping : process(ext_id_i, core_clk_25m_i, lvds_oen_i,
                             lvds_term_i, lvds_o_led_i, lvds_i_led_i,
                             wr2_led_pps_i, wr2_led2_red_i, wr2_led2_green_i,
                             wr2_led2_blue_i, wr2_sfp2_mod0_i, wr2_sfp2_mod1_i,
                             wr2_sfp2_mod2_i, piggy_onewire_splz_i, wr2_ndac_cs1_i,
                             wr2_ndac_sclk_i, wr2_ndac_din_i, sfp2_tx_los_i,
                             sfp2_tx_fault_i, sfp2_tx_disable_i, sfp2_rate_sel_i,
                             wr2_ndac_cs2_i)
  begin
    case ext_id_i is
      when "0000" => -- Debug Piggy
        ext_ch_io(21 downto 0) <= (others => 'Z');
      when "0001" => -- SFP Piggy (FG900172)
        ext_ch_io(20) <= wr2_led_pps_i;
        ext_ch_io(19) <= wr2_led2_red_i;
        ext_ch_io(18) <= wr2_led2_green_i;
        ext_ch_io(17) <= wr2_led2_blue_i;
        ext_ch_io(16) <= wr2_sfp2_mod0_i;
        ext_ch_io(13) <= wr2_sfp2_mod1_i;
        ext_ch_io(12) <= wr2_sfp2_mod2_i;
        ext_ch_io(11) <= piggy_onewire_splz_i;
        ext_ch_io(10) <= wr2_ndac_cs1_i;
        ext_ch_io(9)  <= wr2_ndac_sclk_i;
        ext_ch_io(8)  <= wr2_ndac_din_i;
        ext_ch_io(4)  <= sfp2_tx_los_i;
        ext_ch_io(3)  <= sfp2_tx_fault_i;
        ext_ch_io(2)  <= sfp2_tx_disable_i;
        ext_ch_io(1)  <= sfp2_rate_sel_i;
        ext_ch_io(0)  <= wr2_ndac_cs2_i;
        ext_ch_io(21) <= 'Z';
        ext_ch_io(15 downto 14) <= (others => 'Z');
        ext_ch_io(7 downto 5) <= (others => 'Z');
      when "0010" => -- Ethernet Piggy (FG900173)
        ext_ch_io(1) <= core_clk_25m_i;
        ext_ch_io(21 downto 2) <= (others => 'Z');
      when "0011" => -- FastIO Piggy (FG900174)
        ext_ch_io(21 downto 18) <= (others => 'Z');
        ext_ch_io(13) <= lvds_oen_i(0); -- Output enable for FastIO 0
        ext_ch_io(17) <= lvds_oen_i(1); -- Output enable for FastIO 1
        ext_ch_io(8) <= lvds_oen_i(2);  -- Output enable for FastIO 2
        ext_ch_io(12) <= lvds_term_i(0); -- Termination for FastIO 0
        ext_ch_io(16) <= lvds_term_i(1); -- Termination for FastIO 1
        ext_ch_io(10) <= lvds_term_i(2); -- Termination for FastIO 2
        ext_ch_io(15) <= lvds_o_led_i(0); -- Output LED for FastIO 0
        ext_ch_io(19) <= lvds_o_led_i(1); -- Output LED for FastIO 1
        ext_ch_io(11) <= lvds_o_led_i(2); -- Output LED for FastIO 2
        ext_ch_io(14) <= lvds_i_led_i(0); -- Input LED for FastIO 0
        ext_ch_io(18) <= lvds_i_led_i(1); -- Input LED for FastIO 1
        ext_ch_io(9) <= lvds_i_led_i(2);  -- Input LED for FastIO 2
        ext_ch_io(7 downto 0) <= (others => 'Z');
      when others =>
        ext_ch_io(21 downto 0) <= (others => 'Z');
    end case;
  end process piggy_id_mapping;
end architecture rtl;
