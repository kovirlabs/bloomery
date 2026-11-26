# A broken "new version" for the rollback check: `prepare` works (so
# migrations run), but the server exits at once.
ARG BASE=wrought:dev
FROM ${BASE}
LABEL io.bloomery.test="bad"
USER root
RUN mv /usr/local/bin/wrought-entrypoint /usr/local/bin/wrought-entrypoint.real \
    && printf '%s\n' '#!/bin/bash' \
       'if [ "${1:-serve}" = serve ]; then echo "bad image: refusing to serve" >&2; exit 1; fi' \
       'exec /usr/local/bin/wrought-entrypoint.real "$@"' \
       > /usr/local/bin/wrought-entrypoint \
    && chmod 755 /usr/local/bin/wrought-entrypoint
USER wrought
