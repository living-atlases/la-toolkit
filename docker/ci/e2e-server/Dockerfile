# The server docker/ci/e2e.sh deploys to: a bare Ubuntu with what a first deploy
# needs to reach it (sshd, python3, sudo without password for ubuntu). Nothing
# runs on it but sshd; the deploy is a check and changes nothing.
FROM ubuntu:24.04
RUN apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
      ca-certificates openssh-server python3 python3-apt sudo \
    && rm -rf /var/lib/apt/lists/* \
    && mkdir -p /run/sshd /home/ubuntu/.ssh \
    && echo 'ubuntu ALL=(ALL) NOPASSWD:ALL' > /etc/sudoers.d/ubuntu \
    && chown -R ubuntu:ubuntu /home/ubuntu/.ssh && chmod 700 /home/ubuntu/.ssh \
    && ssh-keygen -A
EXPOSE 22
CMD ["/usr/sbin/sshd", "-D", "-e"]
