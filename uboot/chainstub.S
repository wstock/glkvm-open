/* Position-independent: copy the payload that follows this 4 KiB page down to
 * U-Boot text base and enter it. Length (bytes, multiple of 8) is patched in. */
	.text
	.globl _start
_start:
	adr	x0, _start
	add	x1, x0, #0x1000
	ldr	x2, dst
	ldr	x3, len
1:	ldr	x4, [x1], #8
	str	x4, [x2], #8
	subs	x3, x3, #8
	b.gt	1b
	ic	iallu
	dsb	sy
	isb
	ldr	x5, dst
	br	x5
	.balign 8
dst:	.quad	0x40200000
len:	.quad	0xdeadbeefcafef00d
