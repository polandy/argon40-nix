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
