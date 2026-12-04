# Oracle Database 12.2.0.1 (SE2 ou EE) em Oracle Linux 7.
#
# O binário NÃO faz parte deste repositório (a licença da Oracle não permite
# redistribuí-lo). Antes do build, descarregar linuxx64_12201_database.zip de
# oracle.com e colocá-lo na raiz do repo (está no .gitignore).

# Base oficial da Oracle no ghcr.io (sem rate limit do Docker Hub).
# Fica no OL7: o Oracle 12.2 não é certificado em OL8+ e o pacote preinstall do 12cR2 só existe nos repos do OL7.
FROM ghcr.io/oracle/oraclelinux:7-slim AS base

ARG ORACLE_EDITION=SE2

ENV ORACLE_BASE=/u01/app/oracle \
    ORACLE_HOME=/u01/app/oracle/product/12.2.0/dbhome_1 \
    ORACLE_SID=xe \
    ORACLE_EDITION=${ORACLE_EDITION}
ENV PATH=${ORACLE_HOME}/bin:${PATH}

# O pacote preinstall cria o utilizador oracle, os grupos e os parâmetros de kernel.
RUN yum install -y oracle-database-server-12cR2-preinstall unzip hostname && \
    yum clean all && rm -rf /var/cache/yum && \
    mkdir -p ${ORACLE_BASE}/oradata /u01/app/oraInventory /docker-entrypoint-initdb.d && \
    chown -R oracle:oinstall /u01 /docker-entrypoint-initdb.d

# ---------------------------------------------------------------------------
FROM base AS builder

COPY --chown=oracle:oinstall db_inst.rsp /install/

USER oracle
# O zip entra por bind mount: não fica em nenhuma camada, nem desta stage.
# O instalador descompactado é apagado no mesmo RUN.
# O runInstaller devolve 6 quando só há avisos de pré-requisitos: aceitar 0 e 6.
RUN --mount=type=bind,source=linuxx64_12201_database.zip,target=/tmp/db.zip \
    cd /install && \
    sed -i "s|###ORACLE_EDITION###|${ORACLE_EDITION}|; s|###ORACLE_HOME###|${ORACLE_HOME}|; s|###ORACLE_BASE###|${ORACLE_BASE}|" db_inst.rsp && \
    unzip -q /tmp/db.zip && \
    ./database/runInstaller -silent -force -waitforcompletion \
        -ignoresysprereqs -ignoreprereq -responseFile /install/db_inst.rsp; \
    rc=$?; rm -rf /install/database; [ $rc -eq 0 ] || [ $rc -eq 6 ] || exit $rc

# ---------------------------------------------------------------------------
# Imagem final: só o ORACLE_HOME instalado, sem o zip nem o instalador.
FROM base

COPY --from=builder --chown=oracle:oinstall /u01 /u01
# Os limites do preinstall (memlock, nofile...) ultrapassam os do contentor e o
# pam_limits recusa o `su oracle`. Em Docker, os limites vêm de `ulimits` no compose.
RUN rm -f /etc/security/limits.d/oracle-database-server-12cR2-preinstall.conf && \
    /u01/app/oraInventory/orainstRoot.sh && echo | ${ORACLE_HOME}/root.sh && \
    mkdir -p /docker-entrypoint-startdb.d && chown oracle:oinstall /docker-entrypoint-startdb.d

COPY --chmod=755 scripts/entrypoint.sh scripts/healthcheck.sh /opt/oracle/

EXPOSE 1521 8080
VOLUME ["/u01/app/oracle/oradata"]

HEALTHCHECK --interval=30s --timeout=10s --start-period=20m --retries=5 \
    CMD /opt/oracle/healthcheck.sh

ENTRYPOINT ["/opt/oracle/entrypoint.sh"]
CMD [""]
