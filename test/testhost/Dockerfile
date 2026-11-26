# A stand-in for a freshly installed server: Debian with systemd and sshd,
# nothing else. `make testhost-up` runs it; Ansible then configures it over
# SSH exactly like a bare-metal machine (Docker runs inside it).
ARG BASE=debian:trixie
FROM ${BASE}
ENV container=docker
RUN apt-get update \
    && apt-get install -y --no-install-recommends \
       systemd systemd-sysv dbus openssh-server python3 sudo iproute2 ca-certificates \
    && rm -rf /var/lib/apt/lists/* \
    && systemctl mask getty.target console-getty.service systemd-logind.service \
       systemd-udevd.service systemd-udevd-kernel.socket systemd-udevd-control.socket \
    && mkdir -p /root/.ssh && chmod 700 /root/.ssh
VOLUME ["/var/lib/docker", "/var/lib/containerd"]
STOPSIGNAL SIGRTMIN+3
CMD ["/sbin/init"]
