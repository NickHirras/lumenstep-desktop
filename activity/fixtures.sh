# SPDX-License-Identifier: GPL-2.0-or-later
# A made-up computer for Activity Monitor to read: two graphics cards, sensors, a battery, a disk,
# a network, pressure and services. activity/test.sh and activity/bench source it in their container,
# where /tmp/drm is also /sys/class/drm. Point the monitor at it with LUMEN_ACTIVITY_SYS_ROOT=/tmp/sim-sys,
# LUMEN_ACTIVITY_PROC_ROOT=/tmp/sim-proc and LUMEN_ACTIVITY_SERVICES_FILE=/tmp/sim-services.tsv.
mkdir -p /tmp/drm/card0/device/hwmon/hwmon10 /tmp/drm/card1/device/hwmon/hwmon11
echo 61 >/tmp/drm/card0/device/gpu_busy_percent
echo 42 >/tmp/drm/card1/device/gpu_busy_percent
echo 1073741824 >/tmp/drm/card0/device/mem_info_vram_used
echo 4294967296 >/tmp/drm/card0/device/mem_info_vram_total
echo "AMD Radeon RX 6500M" >/tmp/drm/card0/device/product_name
echo "AMD Radeon 680M" >/tmp/drm/card1/device/product_name
echo 536870912 >/tmp/drm/card1/device/mem_info_vram_total
echo 335544320 >/tmp/drm/card1/device/mem_info_vram_used
printf "0: 600Mhz\n1: 2420Mhz *\n" >/tmp/drm/card0/device/pp_dpm_sclk
printf "0: 800Mhz\n1: 1800Mhz *\n" >/tmp/drm/card0/device/pp_dpm_mclk
echo amdgpu >/tmp/drm/card0/device/hwmon/hwmon10/name
echo edge >/tmp/drm/card0/device/hwmon/hwmon10/temp1_label
echo 62000 >/tmp/drm/card0/device/hwmon/hwmon10/temp1_input
echo junction >/tmp/drm/card0/device/hwmon/hwmon10/temp2_label
echo 71000 >/tmp/drm/card0/device/hwmon/hwmon10/temp2_input
echo mem >/tmp/drm/card0/device/hwmon/hwmon10/temp3_label
echo 58000 >/tmp/drm/card0/device/hwmon/hwmon10/temp3_input
echo 2150 >/tmp/drm/card0/device/hwmon/hwmon10/fan1_input
echo 42500000 >/tmp/drm/card0/device/hwmon/hwmon10/power1_average
echo amdgpu >/tmp/drm/card1/device/hwmon/hwmon11/name
echo edge >/tmp/drm/card1/device/hwmon/hwmon11/temp1_label
echo 54000 >/tmp/drm/card1/device/hwmon/hwmon11/temp1_input
echo 18400000 >/tmp/drm/card1/device/hwmon/hwmon11/power1_input

mkdir -p /tmp/sim-sys/class/{hwmon/hwmon0,hwmon/hwmon1,hwmon/hwmon2,hwmon/hwmon3,hwmon/hwmon4,power_supply/AC,power_supply/BAT0} \
         /tmp/sim-sys/devices/system/cpu/cpu{0,1}/cpufreq \
         /tmp/sim-sys/devices/system/cpu/cpu0/thermal_throttle \
         /tmp/sim-sys/firmware/acpi /tmp/sim-sys/block/nvme0n1 \
         /tmp/sim-proc/{net,pressure} /tmp/exports
ln -s /tmp/drm /tmp/sim-sys/class/drm
echo k10temp >/tmp/sim-sys/class/hwmon/hwmon0/name
echo Tctl >/tmp/sim-sys/class/hwmon/hwmon0/temp1_label
echo 66500 >/tmp/sim-sys/class/hwmon/hwmon0/temp1_input
echo 85000 >/tmp/sim-sys/class/hwmon/hwmon0/temp1_max
echo 95000 >/tmp/sim-sys/class/hwmon/hwmon0/temp1_crit
echo nvme >/tmp/sim-sys/class/hwmon/hwmon1/name
echo Composite >/tmp/sim-sys/class/hwmon/hwmon1/temp1_label
echo 49500 >/tmp/sim-sys/class/hwmon/hwmon1/temp1_input
echo 70000 >/tmp/sim-sys/class/hwmon/hwmon1/temp1_max
echo 80000 >/tmp/sim-sys/class/hwmon/hwmon1/temp1_crit
echo spd5118 >/tmp/sim-sys/class/hwmon/hwmon2/name
echo 43000 >/tmp/sim-sys/class/hwmon/hwmon2/temp1_input
echo 75000 >/tmp/sim-sys/class/hwmon/hwmon2/temp1_max
echo ath11k_hwmon >/tmp/sim-sys/class/hwmon/hwmon3/name
echo 52000 >/tmp/sim-sys/class/hwmon/hwmon3/temp1_input
echo thinkpad >/tmp/sim-sys/class/hwmon/hwmon4/name
echo 3320 >/tmp/sim-sys/class/hwmon/hwmon4/fan1_input
echo 2710 >/tmp/sim-sys/class/hwmon/hwmon4/fan2_input
echo 168 >/tmp/sim-sys/class/hwmon/hwmon4/pwm1

echo Mains >/tmp/sim-sys/class/power_supply/AC/type
echo 1 >/tmp/sim-sys/class/power_supply/AC/online
echo Battery >/tmp/sim-sys/class/power_supply/BAT0/type
echo Charging >/tmp/sim-sys/class/power_supply/BAT0/status
echo 74 >/tmp/sim-sys/class/power_supply/BAT0/capacity
echo 31800000 >/tmp/sim-sys/class/power_supply/BAT0/power_now
echo 53200000 >/tmp/sim-sys/class/power_supply/BAT0/energy_now
echo 72000000 >/tmp/sim-sys/class/power_supply/BAT0/energy_full
echo 308 >/tmp/sim-sys/class/power_supply/BAT0/temp
echo 4420000 >/tmp/sim-sys/devices/system/cpu/cpu0/cpufreq/scaling_cur_freq
echo 3850000 >/tmp/sim-sys/devices/system/cpu/cpu1/cpufreq/scaling_cur_freq
echo schedutil >/tmp/sim-sys/devices/system/cpu/cpu0/cpufreq/scaling_governor
echo 0 >/tmp/sim-sys/devices/system/cpu/cpu0/thermal_throttle/core_throttle_count
echo balanced >/tmp/sim-sys/firmware/acpi/platform_profile

printf "259 0 nvme0n1 1000 0 20000 100 500 0 10000 80 0 200 180\n" >/tmp/sim-proc/diskstats
printf "Inter-| Receive | Transmit\n face |bytes packets errs drop fifo frame compressed multicast|bytes packets errs drop fifo colls carrier compressed\n wlan0: 5242880 4000 0 0 0 0 0 0 1048576 1200 0 0 0 0 0 0\n" >/tmp/sim-proc/net/dev
printf "some avg10=1.80 avg60=1.40 avg300=0.90 total=1200\n" >/tmp/sim-proc/pressure/cpu
printf "some avg10=3.20 avg60=2.10 avg300=1.40 total=2200\nfull avg10=0.40 avg60=0.20 avg300=0.10 total=300\n" >/tmp/sim-proc/pressure/memory
printf "some avg10=2.60 avg60=1.90 avg300=1.10 total=1800\nfull avg10=0.30 avg60=0.20 avg300=0.10 total=200\n" >/tmp/sim-proc/pressure/io

printf "User\tpipewire.service\tloaded\tactive\trunning\tPipeWire Multimedia Service\nUser\tdbus.service\tloaded\tactive\trunning\tD-Bus User Message Bus\nUser\tlumen-accounts.service\tloaded\tactive\trunning\tLumenStep Online Accounts\nSystem\tNetworkManager.service\tloaded\tactive\trunning\tNetwork Manager\nUser\tbackup-sync.service\tloaded\tfailed\tfailed\tScheduled Backup Sync\n" >/tmp/sim-services.tsv
