#!/bin/bash -xe

# Disk I/O tuning for Ubicloud runners: the root filesystem and the
# guest's idle handling.

source $HELPER_SCRIPTS/os.sh

# cloud-init grows the root filesystem at first boot, and ext4lazyinit
# then zeroes the new inode tables. Remount with noinit_itable after the
# resize to stop it; in rootflags, online resize would zero them itself.
cat > /etc/systemd/system/skip-root-itable-zeroing.service <<'UNIT'
[Unit]
Description=Skip zeroing the inode tables of the grown root filesystem
After=cloud-init.service cloud-init-network.service

[Service]
Type=oneshot
ExecStart=/usr/bin/mount -o remount,noinit_itable /

[Install]
WantedBy=multi-user.target
UNIT
systemctl enable skip-root-itable-zeroing.service

# The first read of each file after boot updates its atime under relatime,
# and nothing on a runner reads atimes. The kernel rejects noatime in
# rootflags, so set it in fstab.
awk -v OFS='\t' '$1 !~ /^#/ && $2 == "/" && $4 !~ /(^|,)noatime(,|$)/ { $4 = $4 ",noatime" } { print }' /etc/fstab > /etc/fstab.new
mv /etc/fstab.new /etc/fstab
if ! findmnt --fstab --noheadings --output OPTIONS --mountpoint / | tr ',' '\n' | grep -qx noatime; then
  echo "Failed to add the noatime option to the root filesystem in /etc/fstab"
  exit 1
fi

# Without a cpuidle driver an idle vCPU halts at once, and each synchronous
# write pays for the halt exit and the wakeup on completion. haltpoll polls
# briefly first. It needs force=1 under Cloud Hypervisor, and only exists on
# x86. Some kernels, such as 22.04's 6.8 Azure kernel, ship it in
# linux-modules-extra, so install that for each kernel that lacks it.
if is_x64; then
  for kernel in $(linux-version list); do
    if ! modinfo -k "$kernel" cpuidle-haltpoll > /dev/null 2>&1; then
      apt-get install -y --no-install-recommends "linux-modules-extra-$kernel"
    fi
    if ! modinfo -k "$kernel" cpuidle-haltpoll > /dev/null; then
      echo "Kernel $kernel has no cpuidle-haltpoll module"
      exit 1
    fi
  done
  echo "cpuidle-haltpoll" > /etc/modules-load.d/cpuidle-haltpoll.conf
  echo "options cpuidle-haltpoll force=1" > /etc/modprobe.d/cpuidle-haltpoll.conf
fi

# An fsync commits the whole ext4 journal transaction, several blocks each
# a round trip to the disk. With fast_commit it writes a small record of the
# inode changes instead.
root_dev=$(findmnt --noheadings --first-only --output SOURCE --target /)
tune2fs -O fast_commit "$root_dev"
if ! dumpe2fs -h "$root_dev" 2>/dev/null | grep -q '^Filesystem features:.*\bfast_commit\b'; then
  echo "Failed to enable fast_commit on $root_dev"
  exit 1
fi
