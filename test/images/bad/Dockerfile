# A broken "new version" for the rollback check: `prepare` works (so
# migrations run), but the server exits at once.
ARG BASE=hammerwright:dev
FROM ${BASE}
LABEL io.ingotyard.test="bad"
USER root
RUN mv /usr/local/bin/hammerwright-entrypoint /usr/local/bin/hammerwright-entrypoint.real \
    && printf '%s\n' '#!/bin/bash' \
       'if [ "${1:-serve}" = serve ]; then echo "bad image: refusing to serve" >&2; exit 1; fi' \
       'exec /usr/local/bin/hammerwright-entrypoint.real "$@"' \
       > /usr/local/bin/hammerwright-entrypoint \
    && chmod 755 /usr/local/bin/hammerwright-entrypoint
USER hammerwright
