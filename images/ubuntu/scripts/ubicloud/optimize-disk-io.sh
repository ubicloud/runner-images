#!/bin/bash -xe

# Disk I/O tuning for Ubicloud runners: the root filesystem and the
# guest's idle handling.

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
