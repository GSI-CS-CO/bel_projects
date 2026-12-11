TARGET      = scu4slim
DEVICE      = 10AX027E3
FLASH       = MT25QU512
SPI_LANES   = ASx4
RAM_SIZE    = 180224
SHARED_SIZE = 80K
USRCPUCLK   = 125000
VERSION     = 1.0.1
PATHSCU     = ../../../top/gsi_scu
CFLAGS      = -I. -I$(PSCU)/include -I$(WRPC_IMPORT) -I$(PATHSCU) -DHISTORY -fno-toplevel-reorder -DSCU4SLIM

include ../../build.mk

# SCU firmware lists its sources explicitly below
INCLUDES      :=

CFLAGS        += -O2

$(TARGET).elf: $(PATHSCU)/main.c  $(INCPATH)/display.c  $(PATHSCU)/cb.c \
               $(PATHSCU)/scu_bus.c $(PATHSCU)/scu_mil.c $(PATHSCU)/fg.c  \
               $(PATHSCU)/dow_crc.c $(PATHSCU)/history.c \
               $(PATHSCU)/w1-hw.c $(WRPC_IMPORT)/dev/w1.c $(WRPC_IMPORT)/dev/w1-temp.c \
               $(INCPATH)/mprintf.c $(INCPATH)/irq.c $(INCPATH)/mini_sdb.c \
               $(INCPATH)/stack-check.c $(INCPATH)/aux.c $(INCPATH)/sdb_add.c \
               $(INCPATH)/assert.c \
               $(WRPC_IMPORT)/printf.c $(WRPC_IMPORT)/uart.c \
               $(WRPC_IMPORT)/vsprintf-full.c $(WRPC_IMPORT)/div64.c

clean::
	rm -f $(PATHSCU)/main.o $(W1)/dev/*.o
