TARGET		= ifa8
DEVICE		= EP1C20F400C7
FLASH		  = EPCS4
RAM_SIZE	= 32768
PIFA      = ../../top/gsi_ifa8
CFLAGS    = -I$(PHK)/include -I$(PIFA)
USRCPUCLK = 125000

include ../build.mk


# The IFA8 is updated with a compressed .rbf (BITSTREAM_COMPRESSION=ON in
# $(TARGET).opt, ON_CHIP_BITSTREAM_DECOMPRESSION in the qsf). The .rpd of
# build.mk is not used for this project.
all:	$(TARGET).rbf

%.rbf:	%.sof %.opt
	$(QUARTUS_BIN)/quartus_cpf -c -o $*.opt $< $@

.PHONY:	$(TARGET).rpd
$(TARGET).rpd: ;

# Quartus 13.0 (needed for Cyclone I) doesn't know "-m $(SPI_LANES)"
$(TARGET).jic:	$(TARGET).sof $(TARGET).opt
	$(QUARTUS_BIN)/quartus_cpf -c -o $(TARGET).opt -d $(FLASH) -s $(DEVICE) $< $@

clean::
	rm -f $(TARGET).rbf
