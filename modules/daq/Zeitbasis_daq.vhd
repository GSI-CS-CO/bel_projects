
-- TITLE "'zeitbasis' => Autor: R.Hartmann, Stand: 06.04.2009, Vers: V01 ";

library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.STD_LOGIC_ARITH.ALL;
USE IEEE.STD_LOGIC_unsigned.all;
use IEEE.MATH_REAL.ALL;


entity zeitbasis_daq is
	generic
    (
    CLK_in_Hz: INTEGER              := 125_000_000;
    diag_on:   INTEGER range 0 to 1 := 0
    );
	port
    (
		-- Input ports
			Res				        : IN	STD_LOGIC := '0';
			Clk			        	: IN	STD_LOGIC;

		-- Output ports

      Ena_every_1us     :  out std_logic;
      Ena_every_10us    :  out std_logic;
      Ena_every_100us   :  out std_logic;
      Ena_every_1ms     :  out std_logic;
      Ena_every_250ns   :  out std_logic

    );
end zeitbasis_daq;


architecture arch_zeitbasis_daq of zeitbasis_daq is

  CONSTANT	CLK_in_ps			          : INTEGER	:= (1_000_000_000 / (CLK_in_Hz / 1000));       -- 8000ps bei 125MHz


  CONSTANT	c_Ena_every_1us_cnt		  : INTEGER	:= 1000 	    * 1000 / CLK_in_ps;    --for real

  -- 250ns is no integer multiple of the clock period (31.25 clocks @ 125MHz). An integer divider would give
  -- 31 clocks = 248ns. Instead a phase accumulator (in ps) is used: the period alternates between
  -- floor/ceil (31/32 clocks @ 125MHz), the mean period is exactly 250ns, max. deviation is 1 clock.
  CONSTANT	c_Ena_every_250ns_ps	  : INTEGER	:= 250        * 1000;
  CONSTANT	c_Ena_every_10us_cnt  	: INTEGER	:= 10_000     * 1000 / CLK_in_ps;    --for real
  CONSTANT	c_Ena_every_100us_cnt	  : INTEGER	:= 100_000    * 1000 / CLK_in_ps;    --for real
  CONSTANT	c_Ena_every_1ms_cnt	    : INTEGER	:= 1_000_000  * 1000 / CLK_in_ps;    --for real




	SIGNAL	s_every_1us		: STD_LOGIC;
  SIGNAL	s_every_250ns	: STD_LOGIC;
  SIGNAL	s_250ns_phase	: INTEGER range 0 to c_Ena_every_250ns_ps - 1;
  SIGNAL	s_every_10us	: STD_LOGIC;
	SIGNAL	s_every_100us	: STD_LOGIC;
 	SIGNAL	s_every_1ms	  : STD_LOGIC;



  component div_n
    generic
      (
      n:  integer := 2;
      diag_on: integer range 0 to 1 := 0
      );
    port
      (
      res:    in	std_logic := '0';
      clk:    in	std_logic;
      ena:    in	std_logic := '1';
      div_o:  out	std_logic
      );
  end component;



BEGIN


  sel_every_1us: div_n
  generic map (n => c_Ena_every_1us_cnt, diag_on => diag_on)
    port map  ( res => res,
                clk => clk,
                ena => '1',
                div_o => s_every_1us
              );

sel_every_250ns: process (clk, res)
  begin
    if res = '1' then
      s_250ns_phase <= 0;
      s_every_250ns <= '0';
    elsif rising_edge(clk) then
      if s_250ns_phase + CLK_in_ps >= c_Ena_every_250ns_ps then
        s_250ns_phase <= s_250ns_phase + CLK_in_ps - c_Ena_every_250ns_ps;
        s_every_250ns <= '1';
      else
        s_250ns_phase <= s_250ns_phase + CLK_in_ps;
        s_every_250ns <= '0';
      end if;
    end if;
  end process sel_every_250ns;


sel_every_10us: div_n
  generic map (n => c_Ena_every_10us_cnt, diag_on => diag_on)
    port map  ( res => res,
                clk => clk,
                ena => '1',
                div_o => s_every_10us
              );

sel_every_100us: div_n
  generic map (n => c_Ena_every_100us_cnt, diag_on => diag_on)
    port map  ( res => res,
                clk => clk,
                ena => '1',
                div_o => s_every_100us
              );

sel_every_1ms: div_n
  generic map (n => c_Ena_every_1ms_cnt, diag_on => diag_on)
    port map  ( res => res,
                clk => clk,
                ena => '1',
                div_o => s_every_1ms
              );




Ena_every_1us	    <= 	s_every_1us;
Ena_every_250ns   <=  s_every_250ns;
Ena_every_10us	  <= 	s_every_10us;
Ena_every_100us   <= 	s_every_100us;
Ena_every_1ms     <= 	s_every_1ms;



END arch_zeitbasis_daq;



