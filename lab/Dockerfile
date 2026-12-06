FROM debian:12

RUN apt-get update \
    && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
        borgbackup openssh-server openssh-client \
    && rm -rf /var/lib/apt/lists/*

COPY client/ /opt/backup/client/
COPY controller/ /opt/backup/controller/
COPY lab/sshd-lab.conf /etc/ssh/sshd_config.d/50-lab.conf
COPY lab/entrypoint.sh /usr/local/bin/lab-entrypoint.sh

RUN chmod 0755 /usr/local/bin/lab-entrypoint.sh \
        /opt/backup/client/install-client.sh \
        /opt/backup/client/sbin/backup-run \
        /opt/backup/controller/install-controller.sh \
        /opt/backup/controller/sbin/backup-ctl

EXPOSE 22
ENTRYPOINT ["/usr/local/bin/lab-entrypoint.sh"]
