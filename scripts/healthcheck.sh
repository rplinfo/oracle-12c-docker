#!/bin/bash
# Saudável só quando os scripts deste arranque terminaram e a instância está OPEN.
[ -f /tmp/.oracle-ready ] || exit 1
status=$(su oracle -s /bin/bash -c "echo 'SET HEADING OFF FEEDBACK OFF
SELECT status FROM v\$instance;' | ${ORACLE_HOME}/bin/sqlplus -S -L / as sysdba" | tr -d '[:space:]')
[ "${status}" = "OPEN" ]
