savedcmd_lkp_schedmon.mod := printf '%s\n'   lkp_schedmon.o | awk '!x[$$0]++ { print("./"$$0) }' > lkp_schedmon.mod
