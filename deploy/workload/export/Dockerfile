# © 2026 aiaiaiai · aiaiaiai.org
# Copies and seals a workload's state on its host (deploy/workload/export-state.sh). Export workload
# state builds it on the runner, so the host installs nothing and the copy needs no network.
FROM alpine:3.22
RUN apk add --no-cache age findutils sqlite
COPY snapshot.sh /snapshot.sh
ENTRYPOINT ["sh", "/snapshot.sh"]
