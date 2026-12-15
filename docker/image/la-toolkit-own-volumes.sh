#!/bin/sh
# Gives the toolkit's volumes back to ubuntu when a host directory mounted on
# them belongs to someone else (issue #3). The only thing, with `apt update`,
# that ubuntu may run with sudo in the image (/etc/sudoers.d/la-toolkit): it
# takes no arguments. It changes the owner of these directories and, inside
# la-inventories only, of what earlier toolkits left there as root (ansible ran
# the tasks on this machine as root until 1.9.0): without following links, and
# never a file with a second hard link, which could be one to a file of root.
set -eu
for dir in /home/ubuntu/ansible/la-inventories /home/ubuntu/ansible/logs \
           /home/ubuntu/.ssh /home/ubuntu/ansible/ala-install; do
  [ -d "$dir" ] && [ ! -L "$dir" ] || continue
  if [ "$(stat -c '%U:%G' "$dir")" != ubuntu:ubuntu ]; then
    echo "Fixing owner of $dir"
    chown ubuntu:ubuntu "$dir"
  fi
done

inv=/home/ubuntu/ansible/la-inventories
if [ -d "$inv" ] && [ ! -L "$inv" ]; then
  find "$inv" -xdev ! -user ubuntu \( -type d -o -type l -o \( -type f -links 1 \) \) \
    -exec chown -h ubuntu:ubuntu {} + -printf 'Fixing owner of %p\n'
fi
