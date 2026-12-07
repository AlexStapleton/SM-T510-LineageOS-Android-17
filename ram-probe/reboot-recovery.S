/* Ask the Linux restart notifier to select Samsung recovery mode. */
.equ SYS_REBOOT, 142
.equ SYS_EXIT, 93
.equ LINUX_REBOOT_MAGIC1, 0xfee1dead
.equ LINUX_REBOOT_MAGIC2, 0x28121969
.equ LINUX_REBOOT_CMD_RESTART2, 0xa1b2c3d4

.text
.global _start
_start:
    ldr w0, =LINUX_REBOOT_MAGIC1
    ldr w1, =LINUX_REBOOT_MAGIC2
    ldr w2, =LINUX_REBOOT_CMD_RESTART2
    adr x3, recovery_mode
    mov x8, SYS_REBOOT
    svc #0

    /* A successful reboot does not return. */
    mov x0, #1
    mov x8, SYS_EXIT
    svc #0

recovery_mode:
    .asciz "recovery"
