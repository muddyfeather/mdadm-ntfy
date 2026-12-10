FROM alpine:3.21

RUN apk add --no-cache bash curl mdadm

COPY mdadm-ntfy.sh /opt/mdadm-ntfy/mdadm-ntfy.sh
RUN chmod +x /opt/mdadm-ntfy/mdadm-ntfy.sh

ENTRYPOINT ["mdadm", "--monitor", "--scan"]
