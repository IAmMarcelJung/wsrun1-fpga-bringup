import os
import time
import machine

CHUNK_BYTES = 1024 # bitstream read buffer

def upload_bitstream(bitstream, freq=10_000_000):

    print(f"machine freq: {machine.freq()}")

    # Setup
    clock   = machine.Pin(0, machine.Pin.OUT)
    reset_n = machine.Pin(1, machine.Pin.OUT)

    # SPI
    fpga_miso = machine.Pin(4, machine.Pin.IN)
    fpga_cs_n = machine.Pin(5, machine.Pin.OUT)
    fpga_sclk = machine.Pin(6, machine.Pin.OUT)
    fpga_mosi = machine.Pin(7, machine.Pin.OUT)

    fpga_spi = machine.SPI(
        mosi=fpga_mosi,
        sck=fpga_sclk,
        miso=fpga_miso,
        polarity=0,
        phase=1,
        baudrate=1_000_000, # Let's try 1 MBaud/s
        bits=8,
        firstbit=machine.SPI.MSB,
    )


    fpga_mode = machine.Pin(2, machine.Pin.OUT)
    fpga_mode(1) # Passive SPI mode
    
    fpga_busy = machine.Pin(3, machine.Pin.IN)

    print(f"fpga_mode: {fpga_mode.value()}")
    print(f"fpga_busy: {fpga_busy.value()}")

    fpga_pad_47 = machine.Pin(8, machine.Pin.IN)
    fpga_pad_46 = machine.Pin(9, machine.Pin.IN)
    fpga_pad_45 = machine.Pin(10, machine.Pin.IN)
    fpga_pad_44 = machine.Pin(11, machine.Pin.IN)
    fpga_pad_43 = machine.Pin(12, machine.Pin.IN)
    fpga_pad_42 = machine.Pin(13, machine.Pin.IN)

    print(f"Starting the clock!")
    
    pwm0 = machine.PWM(clock, freq=10_000_000, duty_u16=32768) # 50% duty
    print(f"fpga clock: {pwm0.freq()}")

    print(f"Reset!")

    reset_n(0)
    time.sleep_ms(10)
    reset_n(1)

    # CS stays asserted for the whole bitstream: the config flash shares these wires and
    # takes the first byte after each CS edge as a command (some make it drive MOSI or erase)
    def write_bitstream_spi(filename, spi_master, cs, active_low=True):
        with open(filename, 'br') as f:
            try:
                cs(not active_low)
                data = f.read(CHUNK_BYTES)
                while data:
                    spi_master.write(data)
                    data = f.read(CHUNK_BYTES)
            finally:
                cs(active_low)

    print(f"Writing the bitstream {bitstream} !")
    write_bitstream_spi(bitstream, fpga_spi, fpga_cs_n)
    
    pwm0 = machine.PWM(clock, freq=freq, duty_u16=32768) # 50% duty
    print(f"fpga clock: {pwm0.freq()}")

PIN_FPGA_BUSY = 3
BUSY_TIMEOUT_MS = 2000

def wait_config_done(timeout_ms=BUSY_TIMEOUT_MS):
    """Wait until fpga_busy is low (configuration finished)."""
    fpga_busy = machine.Pin(PIN_FPGA_BUSY, machine.Pin.IN)
    t0 = time.ticks_ms()
    while fpga_busy.value():
        if time.ticks_diff(time.ticks_ms(), t0) > timeout_ms:
            raise RuntimeError("fpga_busy stuck high: configuration not done")
        time.sleep_ms(1)
