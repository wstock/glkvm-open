# i2ctrace

`LD_PRELOAD` shim that logs what a program writes to and reads from
`/dev/i2c-N`. See the head of `i2ctrace.c` for the line format.

Build for the RM10 with the image's own toolchain (on the build host, after a
`scripts/build.sh` run):

    ~/glkvm-work/output/host/bin/aarch64-buildroot-linux-gnu-gcc -O2 -shared -fPIC \
        -o i2ctrace.so i2ctrace.c -ldl -lpthread

It is a development tool: not in the image.
