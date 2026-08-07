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

    # The throttle above covers the *fan loop's* disk polling, but the OLED
    # display loop calls argonsysinfo_gethddtemp() (SMART I/O) and
    # argonsysinfo_listhddusage() (mdadm -D on the md device, real block
    # reads) directly, once per minute -- fast enough to reset the drives'
    # idle countdown forever: the same failure mode all over again. Cache
    # both behind the same interval so an OLED refresh never touches a disk.
    substituteInPlace src/argonsysinfo.py \
      --replace-fail 'def argonsysinfo_gethddtemp():' 'def argonsysinfo_gethddtemp_uncached():'
    substituteInPlace src/argonsysinfo.py \
      --replace-fail 'def argonsysinfo_listhddusage():' 'def argonsysinfo_listhddusage_uncached():'

    cat >> src/argonsysinfo.py <<'OLEDCACHE_EOF'


# Same caching as argonsysinfo_getmaxhddtemp() above, for the two calls the
# OLED display loop makes every minute. A sleeping drive yields no readings;
# the cache then holds that empty result for the interval, which is correct:
# a sleeping disk needs neither cooling nor a temperature on the display.
_argon_hddtempdict_cache = None


def argonsysinfo_gethddtemp():
    global _argon_hddtempdict_cache
    now = time.monotonic()
    if (_argon_hddtempdict_cache is not None
            and now - _argon_hddtempdict_cache[0] < ARGON_HDD_TEMP_INTERVAL):
        return _argon_hddtempdict_cache[1]
    value = argonsysinfo_gethddtemp_uncached()
    _argon_hddtempdict_cache = (now, value)
    return value


_argon_hddusage_cache = None


def argonsysinfo_listhddusage():
    global _argon_hddusage_cache
    now = time.monotonic()
    if (_argon_hddusage_cache is not None
            and now - _argon_hddusage_cache[0] < ARGON_HDD_TEMP_INTERVAL):
        return _argon_hddusage_cache[1]
    value = argonsysinfo_listhddusage_uncached()
    _argon_hddusage_cache = (now, value)
    return value
OLEDCACHE_EOF

    # Upstream hardcodes the i2c bus as SMBus(1) with SMBus(0) as fallback.
    # Kernel i2c bus *numbers* are not stable: on BCM2711 with recent kernels
    # the SoC's other controllers (fef04500/fef09500) claim i2c-0 and i2c-1,
    # pushing the GPIO-header bus -- where all Argon hardware lives (fan MCU
    # 0x1a, OLED 0x3c, RTC 0x51) -- up to i2c-3. SMBus(1) still opens fine
    # (the device node exists), so every command goes to the wrong controller
    # and fails silently: the fan never spins, and the OLED/RTC probes report
    # phantom hardware defects. Resolve the bus by its devicetree address
    # (7e804000, identical on every Pi the Argon cases fit) and fall back to
    # the legacy numbers only when no such bus exists (e.g. non-BCM SoCs).
    substituteInPlace src/argonregister.py \
      --replace-fail 'def argonregister_initializebusobj():' 'def argonregister_initializebusobj_legacy():'

    cat >> src/argonregister.py <<'BUSFIX_EOF'


# The GPIO-header i2c controller sits at devicetree address 7e804000 on every
# Pi model the Argon cases fit (BCM2835..BCM2711). Its kernel bus number is
# not stable across kernel versions and overlays, so resolve it by address.
def argonregister_getbusnumber():
    import glob
    import re
    for namefile in glob.glob("/sys/class/i2c-dev/i2c-*/name"):
        try:
            with open(namefile) as f:
                busname = f.read()
        except OSError:
            continue
        if "7e804000" in busname:
            match = re.search(r"/i2c-(\d+)/name$", namefile)
            if match:
                return int(match.group(1))
    return None


def argonregister_initializebusobj():
    busnum = argonregister_getbusnumber()
    if busnum is not None:
        try:
            return smbus.SMBus(busnum)
        except Exception:
            print("Unable to open i2c bus %d, falling back to legacy bus numbers" % busnum)
    return argonregister_initializebusobj_legacy()
BUSFIX_EOF

    # The RAID detail behind the OLED storage/raid screens shelled out to
    # `mdadm -D`, which reads the members' superblocks with O_DIRECT: +2
    # block reads on the active mirror per call, uncachable, and enough to
    # wake a drive that just reached standby (measured 2026-08-07 via
    # /sys/block/sdb/stat: +2 reads on every single invocation). Replace it
    # with a sysfs/procfs implementation -- the same information without any
    # device I/O. "used" is not available in sysfs and reads as 0; the raid
    # screen is the only consumer and shows array health, not usage.
    substituteInPlace src/argonsysinfo.py \
      --replace-fail 'def argonsysinfo_getraiddetail(devname):' 'def argonsysinfo_getraiddetail_mdadm(devname):'

    cat >> src/argonsysinfo.py <<'RAIDSYSFS_EOF'


# sysfs-based replacement for the mdadm -D shell-out -- same return shape,
# no device I/O (mdadm -D reads member superblocks with O_DIRECT and wakes
# sleeping drives). See the nix postPatch note.
def argonsysinfo_getraiddetail(devname):
    base = "/sys/block/" + devname + "/md/"

    def _read(name, default=""):
        try:
            with open(base + name) as f:
                return f.read().strip()
        except OSError:
            return default

    def _int(value):
        try:
            return int(value)
        except ValueError:
            return 0

    devices = _int(_read("raid_disks", "0"))
    degraded = _int(_read("degraded", "0"))
    try:
        # 512-byte sectors -> KiB, matching mdadm's "Array Size" unit
        with open("/sys/block/" + devname + "/size") as f:
            size = int(f.read().strip()) // 2
    except (OSError, ValueError):
        size = 0
    rebuildstat = ""
    if _read("sync_action", "idle") not in ("idle", ""):
        completed = _read("sync_completed", "").split("/")
        if len(completed) == 2:
            try:
                rebuildstat = str(int(completed[0]) * 100 // int(completed[1])) + "%"
            except (ValueError, ZeroDivisionError):
                rebuildstat = ""
    return {"state": _read("array_state", "unknown"),
            "raidtype": _read("level", ""),
            "size": size, "used": 0, "devices": devices,
            "active": devices - degraded, "working": devices - degraded,
            "failed": degraded, "spare": 0, "rebuildstat": rebuildstat}
RAIDSYSFS_EOF

    # Same numbering problem for the OLED probe: [5, 1, 0] is a list of
    # guessed bus numbers and misses the renumbered GPIO bus entirely, which
    # is what produces "Unable to detect OLED on any i2c bus" on perfectly
    # healthy hardware. Probe the resolved bus first, keep the guesses as
    # fallback.
    substituteInPlace src/argoneonoled.py \
      --replace-fail 'def _find_oled_bus():' 'def _oled_bus_candidates():
    from argonregister import argonregister_getbusnumber
    busnum = argonregister_getbusnumber()
    fallback = [5, 1, 0]
    if busnum is None:
        return fallback
    return [busnum] + [b for b in fallback if b != busnum]


def _find_oled_bus():'
    substituteInPlace src/argoneonoled.py \
      --replace-fail 'for bus_num in [5, 1, 0]:' 'for bus_num in _oled_bus_candidates():'

    # A failed speed write must not be recorded as applied: upstream updates
    # prevspeed *before* the try block, so after a single I/O error the daemon
    # considers the speed set and never retries until the target changes.
    # That turns one transient bus error into a permanently wrong fan speed.
    # Record the speed only after the write succeeded so errors are retried.
    substituteInPlace src/argononed.py \
      --replace-fail "$(printf '\t\tprevspeed = newspeed\n\t\ttry:')" "$(printf '\t\ttry:')"
    substituteInPlace src/argononed.py \
      --replace-fail "$(printf '\t\t\targonregister_setfanspeed(bus, newspeed, argonregsupport)\n\t\t\ttime.sleep(30)')" "$(printf '\t\t\targonregister_setfanspeed(bus, newspeed, argonregsupport)\n\t\t\tprevspeed = newspeed\n\t\t\ttime.sleep(30)')"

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
