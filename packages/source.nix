{
  pkgs,
  lib,
  disableOled ? true,
  ...
}:
pkgs.stdenv.mkDerivation (let
  outPath = placeholder "out";
  outputFilesDir = "${outPath}/lib/share/";
in {
  pname = "argon40-files";
  version = "1.0";

  src = ../.;

  postPatch = ''
    substituteInPlace src/argonsysinfo.py --replace '/usr/sbin/smartctl' ${pkgs.smartmontools}/bin/smartctl
    substituteInPlace src/argonsysinfo.py --replace '/usr/sbin/hddtemp' ${pkgs.hddtemp}/bin/hddtemp

    # Never spin a sleeping disk up just to read its temperature. The fan loop
    # polls every 30s, so without -n standby smartctl wakes every drive twice a
    # minute and HDD spindown can never take effect. On a standby drive smartctl
    # now returns no reading, argonsysinfo_getdevhddtemp() yields -1 and the
    # drive is dropped from the fan curve -- which is correct, since a sleeping
    # disk needs no cooling and the CPU curve still governs the fan.
    #
    # --replace-fail (not --replace) on purpose: src/ is re-downloaded by
    # update.sh via a scheduled workflow, so if upstream ever rewrites this
    # call the build must break loudly instead of silently dropping the fix.
    # hddtemp needs no equivalent flag -- it only wakes drives with --wake-up.
    substituteInPlace src/argonsysinfo.py \
      --replace-fail ' -d sat -A /dev/' ' -n standby -d sat -A /dev/'

    # -n standby above only stops a *sleeping* drive from being woken. A drive
    # that is awake is still read on every poll, and the fan loop polls every
    # 30s -- far more often than any sane standby timeout, so the drive's idle
    # countdown is reset before it can ever elapse. Rename the original and
    # shadow it with a cached wrapper; the small anchor makes the build fail
    # loudly if upstream ever renames the function.
    substituteInPlace src/argonsysinfo.py \
      --replace-fail 'def argonsysinfo_getmaxhddtemp():' 'def argonsysinfo_getmaxhddtemp_uncached():'

    cat >> src/argonsysinfo.py <<'THROTTLE_EOF'


# Poll interval for disk temperatures, in seconds.
#
# This must be longer than the drives' standby timeout (hdparm -S), otherwise
# every poll resets their idle countdown and they can never spin down. Measured
# on an Argon EON with two 10TB drives: at the stock 30s cadence the polled
# drive stayed awake through 16 samples over 40 minutes, while its mirror --
# which md never routes reads to, and which therefore saw no polling I/O --
# slept the entire time.
#
# Caching costs no fan responsiveness that matters: disk temperatures move over
# minutes, not seconds (measured: ~6 C over half an hour), and the CPU
# temperature, which does change quickly, is still read on every cycle. While
# the drives are asleep the uncached call yields no readings at all, so the
# cached value is 0 and the CPU curve governs the fan on its own -- correct,
# since a sleeping disk needs no cooling.
ARGON_HDD_TEMP_INTERVAL = int(os.environ.get("ARGON_HDD_TEMP_INTERVAL", "900"))

_argon_hddtemp_cache = None


def argonsysinfo_getmaxhddtemp():
    global _argon_hddtemp_cache
    now = time.monotonic()
    if (_argon_hddtemp_cache is not None
            and now - _argon_hddtemp_cache[0] < ARGON_HDD_TEMP_INTERVAL):
        return _argon_hddtemp_cache[1]
    value = argonsysinfo_getmaxhddtemp_uncached()
    _argon_hddtemp_cache = (now, value)
    return value
THROTTLE_EOF

    substituteInPlace src/*.py --replace '/etc/argon/' ${outputFilesDir}
  '';

  installPhase = ''
    mkdir -p ${outputFilesDir}

    cp src/argon*.py ${outputFilesDir}

    mkdir -p ${outputFilesDir}/oled

    cp src/oled/*.bin ${outputFilesDir}/oled

    ${lib.optionalString disableOled ''
      # If the file exists, OLED will be enabled
      rm ${outputFilesDir}/argoneonoled.py
    ''}
  '';
})
