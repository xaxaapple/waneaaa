#!/system/bin/sh
# Runs the engine's unit tests on the phone itself (adb shell, or Termux). No root.
#   adb push out /data/local/tmp/wincore
#   adb shell sh /data/local/tmp/wincore/run_core_tests_on_phone.sh
# test_jit_region: memfd dual mapping allowed by SELinux/Knox. test_jit: translated code runs.
# test_mem / test_mmu: software MMU. test_exc: exceptions, sysregs, timers.
cd "$(dirname "$0")"
chmod +x test_* 2>/dev/null
echo "== device"; getprop ro.product.model; getprop ro.build.version.release; uname -a
grep -m1 -i "CPU part\|Hardware" /proc/cpuinfo
ulimit -s 65520 2>/dev/null
bad=0
for t in test_classify test_jit_region test_operands test_jit test_mem test_mmu test_exc; do
  echo "== $t"
  ./$t > /data/local/tmp/$t.log 2>&1; rc=$?
  tail -4 /data/local/tmp/$t.log
  echo "exit code: $rc"
  [ $rc -eq 0 ] || bad=1
done
[ $bad -eq 0 ] && echo "ALL PASSED" || echo "SOME FAILED (send me /data/local/tmp/test_*.log)"
