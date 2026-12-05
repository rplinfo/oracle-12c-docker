#!/bin/bash
# Entrypoint genérico: cria a BD no primeiro arranque, reaproveita o volume nos
# seguintes, corre /docker-entrypoint-initdb.d (.sql, .sh, .dmp) no 1.º arranque e
# /docker-entrypoint-startdb.d (.sql, .sh) em todos os arranques.
set -euo pipefail

: "${ORACLE_PWD:?defina ORACLE_PWD (senha de SYS/SYSTEM)}"
: "${DBCA_TOTAL_MEMORY:=2048}"
: "${CHARACTER_SET:=AL32UTF8}"
: "${CREATE_AS_CDB:=false}"
: "${ORACLE_PDB:=pdb1}"
: "${WEB_CONSOLE:=false}"
: "${APEX:=false}"
: "${IMPORT_FROM_VOLUME:=false}"
: "${IMPDP_OPTIONS:=}"
: "${PROCESSES:=300}"

DATA="${ORACLE_BASE}/oradata"
MARKER="${DATA}/.initialized"
# Fora do volume: só existe depois de os scripts deste arranque terminarem (lido pelo healthcheck).
READY_FLAG=/tmp/.oracle-ready
INITDB=/docker-entrypoint-initdb.d
STARTDB=/docker-entrypoint-startdb.d
export NLS_LANG=".${CHARACTER_SET}"

log() { echo "[oracle] $*"; }
as_oracle() { su oracle -s /bin/bash -c "export NLS_LANG=${NLS_LANG}; $*"; }
sql() { as_oracle "${ORACLE_HOME}/bin/sqlplus -S -L / as sysdba $*"; }

die() { log "ERRO: $*"; exit 1; }

# Valores errados falham já, com mensagem clara, em vez de o dbca falhar a meio.
validate_config() {
    [[ "${DBCA_TOTAL_MEMORY}" =~ ^[0-9]+$ ]] || die "DBCA_TOTAL_MEMORY tem de ser um número em MB (recebido: '${DBCA_TOTAL_MEMORY}')"
    # Abaixo disto o dbca falha com "SGA size does not meet the recommended minimum".
    [ "${DBCA_TOTAL_MEMORY}" -ge 1024 ] || die "DBCA_TOTAL_MEMORY=${DBCA_TOTAL_MEMORY} é pouco: o mínimo é 1024 MB (recomendado 2048+)"
    if [ "${APEX}" = true ]; then
        # A política de senhas do APEX recusa senhas simples (ex.: "oracle"): por isso não reaproveita o ORACLE_PWD.
        [ -n "${APEX_ADMIN_PWD:-}" ] || die "APEX=true exige APEX_ADMIN_PWD (senha forte: maiúscula, número e pontuação, ex.: 0Racle\$)"
        [ "${WEB_CONSOLE}" = true ] || log "AVISO: APEX=true sem WEB_CONSOLE=true: o APEX fica instalado mas sem HTTP na porta 8080"
    fi
    [[ "${PROCESSES}" =~ ^[0-9]+$ ]] && [ "${PROCESSES}" -ge 100 ] || die "PROCESSES tem de ser um número >= 100 (recebido: '${PROCESSES}')"
}

if [ "${ENABLE_OWNERSHIP_FIX:-false}" = true ]; then
    chown -R oracle:oinstall "${DATA}" "${INITDB}"
fi

configure_listener() {
    cat > "${ORACLE_HOME}/network/admin/listener.ora" <<EOF
LISTENER = (DESCRIPTION_LIST = (DESCRIPTION =
  (ADDRESS = (PROTOCOL = TCP)(HOST = 0.0.0.0)(PORT = 1521))
  (ADDRESS = (PROTOCOL = IPC)(KEY = EXTPROC1521))))
DEDICATED_THROUGH_BROKER_LISTENER = ON
EOF
    chown oracle:oinstall "${ORACLE_HOME}/network/admin/listener.ora"
    as_oracle "${ORACLE_HOME}/bin/lsnrctl start" >/dev/null
}

# spfile e orapw vivem no volume, para sobreviverem à recriação do contentor.
link_db_files() {
    for f in "spfile${ORACLE_SID}.ora" "orapw${ORACLE_SID}"; do
        ln -sf "${DATA}/${f}" "${ORACLE_HOME}/dbs/${f}"
    done
    grep -q "^${ORACLE_SID}:" /etc/oratab || echo "${ORACLE_SID}:${ORACLE_HOME}:N" >> /etc/oratab
}

# O audit_file_dest tem de existir ou o STARTUP aborta (ORA-09925). Volumes antigos
# ainda apontam para ${ORACLE_BASE}/admin, que vive na camada do contentor.
ensure_audit_dirs() {
    mkdir -p "${DATA}/admin/adump" "${ORACLE_BASE}/admin/${ORACLE_SID}/adump"
    chown -R oracle:oinstall "${DATA}/admin" "${ORACLE_BASE}/admin"
}

# Devolve o resultado de uma query de um valor, sem espaços.
sql_value() {
    printf 'SET HEADING OFF FEEDBACK OFF PAGESIZE 0\n%s\n' "$1" | sql | tr -d '[:space:]'
}

assert_open() {
    local status
    status=$(sql_value 'SELECT status FROM v$instance;')
    if [ "${status}" != "OPEN" ]; then
        log "ERRO: a instância não ficou OPEN (estado: '${status:-indisponível}'). Ver o alert log acima."
        exit 1
    fi
}

create_database() {
    log "1.º arranque: a criar a BD ${ORACLE_SID} (CDB=${CREATE_AS_CDB}, charset=${CHARACTER_SET})"
    local cdb_opts="-createAsContainerDatabase false"
    if [ "${CREATE_AS_CDB}" = true ]; then
        cdb_opts="-createAsContainerDatabase true -numberOfPDBs 1 -pdbName ${ORACLE_PDB} -pdbAdminPassword ${ORACLE_PWD}"
    fi
    as_oracle "${ORACLE_HOME}/bin/dbca -silent -createDatabase \
        -templateName General_Purpose.dbc \
        -gdbName ${ORACLE_SID} -sid ${ORACLE_SID} ${cdb_opts} \
        -characterSet ${CHARACTER_SET} -totalMemory ${DBCA_TOTAL_MEMORY} \
        -sysPassword ${ORACLE_PWD} -systemPassword ${ORACLE_PWD} \
        -initParams processes=${PROCESSES} \
        -emConfiguration NONE -datafileDestination ${DATA}"

    mv "${ORACLE_HOME}/dbs/spfile${ORACLE_SID}.ora" "${ORACLE_HOME}/dbs/orapw${ORACLE_SID}" "${DATA}/"
    link_db_files

    # O dbca põe o audit fora do volume: passa para dentro a partir do próximo arranque.
    ensure_audit_dirs
    sql <<SQL
ALTER SYSTEM SET audit_file_dest='${DATA}/admin/adump' SCOPE=SPFILE;
SQL
    # A BD já existe: mesmo que o init falhe a seguir, o próximo arranque não volta a correr o dbca.
    touch "${MARKER}"

    if [ "${CREATE_AS_CDB}" = true ]; then
        echo "ALTER PLUGGABLE DATABASE ${ORACLE_PDB} SAVE STATE;" | sql
    fi
}

# O 12.2 já não traz o APEX instalado na BD (só os scripts em $ORACLE_HOME/apex).
# Instala-o quando APEX=true e ainda não está no dba_registry, também em volumes existentes.
setup_apex() {
    [ "${APEX}" = true ] || return 0
    [ -n "$(sql_value "SELECT version FROM dba_registry WHERE comp_id = 'APEX';")" ] && return 0

    log "A instalar o APEX (demora ~5 minutos; log em /tmp/apexins.log)"
    ( cd "${ORACLE_HOME}/apex" && echo exit | sql "@apexins.sql SYSAUX SYSAUX TEMP /i/" > /tmp/apexins.log 2>&1 )
    [ "$(sql_value "SELECT status FROM dba_registry WHERE comp_id = 'APEX';")" = VALID ] \
        || die "a instalação do APEX falhou: ver /tmp/apexins.log dentro do contentor"

    log "A configurar o APEX no gateway PL/SQL embebido (XDB)"
    ( cd "${ORACLE_HOME}/apex" && printf '%s\n\n' "${ORACLE_HOME}" | sql @apex_epg_config_core.sql >/dev/null )
    echo "ALTER USER ANONYMOUS ACCOUNT UNLOCK;" | sql >/dev/null

    # O apxconf/apxchpwd lêem a senha com ACCEPT ... HIDE, que fica vazio sem terminal:
    # usa-se a mesma API que eles chamam. A senha vai por stdin, nunca na linha de comandos.
    local schema pwd
    schema=$(sql_value "SELECT schema FROM dba_registry WHERE comp_id = 'APEX';")
    pwd=${APEX_ADMIN_PWD//\'/\'\'}
    sql <<SQL >/dev/null || die "não foi possível definir a senha do ADMIN do APEX (APEX_ADMIN_PWD cumpre a política? maiúscula, número e pontuação)"
WHENEVER SQLERROR EXIT FAILURE
SET DEFINE OFF
ALTER SESSION SET CURRENT_SCHEMA = ${schema};
DECLARE
    l_user_id NUMBER;
BEGIN
    SELECT MIN(user_id) INTO l_user_id FROM wwv_flow_fnd_user
     WHERE security_group_id = 10 AND user_name = 'ADMIN';
    wwv_flow_security.g_security_group_id := 10;
    wwv_flow_security.g_user := 'ADMIN';
    wwv_flow_fnd_user_int.create_or_update_user(p_user_id  => l_user_id,
                                                p_username => 'ADMIN',
                                                p_email    => 'ADMIN',
                                                p_password => '${pwd}');
    COMMIT;
END;
/
SQL
    log "APEX pronto: http://<host>:8080/apex (workspace INTERNAL, user ADMIN)"
}

impdp_file() {
    local file name
    file=$(basename "$1"); name=${file%.dmp}
    sql <<EOF
CREATE OR REPLACE DIRECTORY IMPDP AS '${INITDB}';
CREATE TABLESPACE ${name} DATAFILE '${DATA}/${name}.dbf' SIZE 100M AUTOEXTEND ON NEXT 100M MAXSIZE UNLIMITED;
CREATE USER ${name} IDENTIFIED BY "${ORACLE_PWD}" DEFAULT TABLESPACE ${name} QUOTA UNLIMITED ON ${name};
GRANT CONNECT, RESOURCE TO ${name};
EOF
    # nologfile: o initdb é normalmente montado read-only e o impdp falharia a escrever o log lá.
    as_oracle "${ORACLE_HOME}/bin/impdp userid=\"'/ as sysdba'\" directory=IMPDP dumpfile=${file} nologfile=y ${IMPDP_OPTIONS}" || true
}

# run_scripts <pasta> <etiqueta> <aceita_dmp>
run_scripts() {
    local dir=$1 tag=$2 dmp=$3 f
    [ -d "${dir}" ] || return 0
    shopt -s nullglob
    for f in "${dir}"/*; do
        case "$f" in
            *.sh)  log "[${tag}] ${f}"; . "$f" ;;
            *.sql) log "[${tag}] ${f}"; echo exit | sql "@${f}" ;;
            *.dmp) if [ "${dmp}" = true ]; then log "[${tag}] ${f}"; impdp_file "$f"; else log "[${tag}] .dmp só é suportado no initdb: a ignorar ${f}"; fi ;;
            *)     log "[${tag}] a ignorar ${f}" ;;
        esac
    done
    shopt -u nullglob
}

# processes é estático: se o valor pedido mudou desde a criação, grava no spfile e reinicia.
apply_processes() {
    local current
    current=$(printf 'SET HEADING OFF FEEDBACK OFF\nSELECT value FROM v$parameter WHERE name = '"'"'processes'"'"';\n' | sql | tr -d '[:space:]')
    if [ "${current}" != "${PROCESSES}" ]; then
        log "processes: ${current} -> ${PROCESSES} (a reiniciar a instância)"
        printf 'ALTER SYSTEM SET processes=%s SCOPE=SPFILE;\nSHUTDOWN IMMEDIATE;\nSTARTUP;\n' "${PROCESSES}" | sql >/dev/null
        assert_open
    fi
}

shutdown_db() {
    log "A parar a BD"
    echo "SHUTDOWN IMMEDIATE;" | sql || true
    as_oracle "${ORACLE_HOME}/bin/lsnrctl stop" >/dev/null || true
    exit 0
}

if [ -n "${1:-}" ]; then
    exec "$@"
fi

rm -f "${READY_FLAG}"
validate_config
configure_listener

first_start=false
if [ -f "${MARKER}" ]; then
    log "Volume com BD existente: a arrancar"
    link_db_files
    ensure_audit_dirs
    echo "STARTUP;" | sql
else
    create_database
    first_start=true
fi
assert_open
apply_processes
setup_apex
# Em todos os arranques: idempotente e corrige volumes criados com o alias LISTENER_<SID>.
echo "ALTER SYSTEM SET local_listener='(ADDRESS=(PROTOCOL=TCP)(HOST=localhost)(PORT=1521))' SCOPE=BOTH;" | sql >/dev/null

if [ "${WEB_CONSOLE}" = true ]; then
    echo "EXEC DBMS_XDB.sethttpport(8080);" | sql
else
    echo "EXEC DBMS_XDB.sethttpport(0);" | sql
fi

if [ "${first_start}" = true ] || [ "${IMPORT_FROM_VOLUME}" = true ]; then
    run_scripts "${INITDB}" init true
fi
run_scripts "${STARTDB}" startdb false

# Sem isto o service só aparece no listener ao fim de até 60s (ORA-12514 nas primeiras ligações).
echo "ALTER SYSTEM REGISTER;" | sql >/dev/null
touch "${READY_FLAG}"
log "Database ready to use."

trap shutdown_db INT TERM
ALERT_LOG="${ORACLE_BASE}/diag/rdbms/${ORACLE_SID,,}/${ORACLE_SID}/trace/alert_${ORACLE_SID}.log"
tail -F "${ALERT_LOG}" 2>/dev/null &
wait $!
