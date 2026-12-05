# oracle-12c-docker

> **Projeto não oficial, sem ligação à Oracle.** O Oracle Database exige licença própria. Este repositório não distribui o binário: contém só a receita para construir a imagem a partir do instalador que cada um obtém junto da Oracle.

Imagem Docker do Oracle Database 12.2.0.1 (SE2 ou EE) para desenvolvimento local.
Genérica: não sabe nada de nenhum projeto. Cada projeto injeta os seus scripts em `/docker-entrypoint-initdb.d`.

## Obter a imagem

A imagem **não é distribuída**: cada pessoa descarrega o instalador da Oracle e constrói a sua própria imagem.

### 1. Descarregar o instalador

O instalador **não está neste repositório**: a licença da Oracle não permite redistribuí-lo.

1. Descarregar `linuxx64_12201_database.zip` (Oracle Database 12c Release 2, 12.2.0.1.0, Linux x86-64) em
   <https://www.oracle.com/technetwork/cn/database/enterprise-edition/downloads/oracle12c-linux-12201-3608234-zhs.html>
   (precisa de conta Oracle e de aceitar a licença).
2. Colocá-lo na raiz deste repositório. O `.gitignore` impede que seja versionado.

### 2. Construir

```bash
git clone https://github.com/rplinfo/oracle-12c-docker.git && cd oracle-12c-docker
# copiar para aqui o linuxx64_12201_database.zip
docker build -t oracle-12c:12.2.0.1-se2 .
docker build --build-arg ORACLE_EDITION=EE -t oracle-12c:12.2.0.1-ee .
```

O build demora ~10–20 min e a imagem final tem ~7 GB. O build multi-stage garante que o zip não fica em nenhuma camada.

## Utilização

### Arranque rápido

```bash
# Só a base de dados
docker run -d --name oracle12 -p 1521:1521 -e ORACLE_PWD=MinhaSenha1 \
  -v oracle12_data:/u01/app/oracle/oradata \
  oracle-12c:12.2.0.1-se2

# Com mais memória e scripts de inicialização
docker run -d --name oracle12 -p 1521:1521 -e ORACLE_PWD=MinhaSenha1 \
  -e DBCA_TOTAL_MEMORY=4096 \
  -v oracle12_data:/u01/app/oracle/oradata \
  -v "$PWD/initdb":/docker-entrypoint-initdb.d:ro \
  oracle-12c:12.2.0.1-se2

# Acompanhar o 1.º arranque
docker logs -f oracle12
```

Com Docker Compose, ver `examples/docker-compose.yaml`.

### Ligação

| Campo | Valor |
|---|---|
| Host | `localhost` |
| Porta | `1521` |
| SID | `xe` (ou o valor de `ORACLE_SID`) |
| Service name | `xe` |
| Utilizador | `system` (ou `sys` como `SYSDBA`) |
| Senha | o valor de `ORACLE_PWD` |

```bash
# JDBC
jdbc:oracle:thin:@localhost:1521/XE

# sqlplus a partir do próprio contentor
docker exec -it oracle12 bash -c 'sqlplus system/"$ORACLE_PWD"@//localhost:1521/xe'
```

### Dados numa pasta do host

Em vez de um volume Docker, os datafiles podem ficar numa pasta do host. A pasta tem de pertencer ao utilizador `oracle` do contentor (uid 54321): ou se faz `sudo chown 54321:54321 /minha/pasta`, ou se liga `ENABLE_OWNERSHIP_FIX=true` e o contentor trata disso em cada arranque.

```bash
docker run -d --name oracle12 -p 1521:1521 -e ORACLE_PWD=MinhaSenha1 \
  -e ENABLE_OWNERSHIP_FIX=true \
  -v /minha/pasta/oradata:/u01/app/oracle/oradata \
  oracle-12c:12.2.0.1-se2
```

O primeiro arranque cria a BD com o `dbca` e demora 3 a 5 minutos (mais ~5 com `APEX=true`, que instala o APEX). Os arranques seguintes reaproveitam o volume e levam ~20 segundos.

O contentor só fica `healthy` quando a instância está `OPEN` e os scripts de init terminaram: usar `depends_on: condition: service_healthy` nos serviços que dependem dele.

### Variáveis

| Variável | Obrigatória | Por omissão | Descrição |
|---|---|---|---|
| `ORACLE_PWD` | sim | — | Senha de SYS/SYSTEM (e do admin da PDB, se for CDB) |
| `ORACLE_SID` | não | `xe` | SID / service name |
| `DBCA_TOTAL_MEMORY` | não | `2048` | Memória da instância em MB (mínimo 1024) |
| `PROCESSES` | não | `300` | Parâmetro `processes`. Se mudar num volume existente, a instância reinicia sozinha para o aplicar |
| `CHARACTER_SET` | não | `AL32UTF8` | Charset da BD |
| `CREATE_AS_CDB` | não | `false` | `true` cria uma CDB com uma PDB |
| `ORACLE_PDB` | não | `pdb1` | Nome da PDB (só com `CREATE_AS_CDB=true`) |
| `WEB_CONSOLE` | não | `false` | Ativa o XDB HTTP na porta 8080 |
| `APEX` | não | `false` | Instala e configura o APEX 5.0 (o 12.2 já não o traz instalado). Pode ligar-se mais tarde num volume existente |
| `APEX_ADMIN_PWD` | com `APEX=true` | — | Senha do ADMIN do APEX. A política do APEX exige maiúscula, número e pontuação (ex.: `0Racle$`): por isso não se reaproveita o `ORACLE_PWD` |
| `IMPORT_FROM_VOLUME` | não | `false` | `true` corre os scripts de init em **todos** os arranques (para scripts que devem correr sempre, preferir `/docker-entrypoint-startdb.d`) |
| `IMPDP_OPTIONS` | não | — | Opções extra para o `impdp` dos `.dmp` (ex.: `REMAP_TABLESPACE=ORIGEM:DESTINO TABLE_EXISTS_ACTION=REPLACE`) |
| `ENABLE_OWNERSHIP_FIX` | não | `false` | `chown` do volume e do initdb para `oracle` |

### Scripts

| Pasta | Quando corre | Tipos |
|---|---|---|
| `/docker-entrypoint-initdb.d` | só no 1.º arranque (ou sempre, com `IMPORT_FROM_VOLUME=true`) | `.sql`, `.sh`, `.dmp` |
| `/docker-entrypoint-startdb.d` | em **todos** os arranques, depois do init | `.sql`, `.sh` |

Correm por ordem alfabética:

- `*.sql`: com o `sqlplus` como `SYSDBA`
- `*.sh`: com `source`, como root
- `*.dmp`: o nome do ficheiro é o nome do schema (`FOO.dmp` → schema `FOO`). O `impdp` cria o tablespace e o utilizador `FOO` (senha = `ORACLE_PWD`) e importa o dump. Se o schema dentro do dump tiver outro nome, usar `IMPDP_OPTIONS="REMAP_SCHEMA=ORIGEM:FOO"`. O aviso `ORA-31684: Object type USER:"FOO" already exists` é esperado: o utilizador é criado antes do import

### Consolas web (porta 8080)

Com `WEB_CONSOLE=true`, mapear a porta 8080:

- EM Express: `http://localhost:8080/em` (user `sys`, senha `ORACLE_PWD`, as sysdba)
- APEX (com `APEX=true`): `http://localhost:8080/apex`, workspace `INTERNAL`, user `ADMIN`, senha `APEX_ADMIN_PWD`

A consola liga e desliga em cada arranque, conforme `WEB_CONSOLE`.

## Build automático e registry privado (opcional)

Para quem quiser publicar a imagem que construiu num registry seu, para uso próprio ou da sua equipa. A imagem contém o binário da Oracle: o registry tem de ser **privado**.

### Build automático (GitHub Actions)

O workflow `.github/workflows/build.yml` descarrega o zip de um link privado, faz o build e publica no ghcr.io da conta dona do repositório (num fork, a tua).

1. Pôr o zip no Dropbox ou no Google Drive, partilhado como "qualquer pessoa com o link". O link nunca vai para o código.
2. No repo, em Settings → Secrets and variables → Actions:
   - secret `ORACLE_ZIP_URL`: o link
   - variable `ORACLE_ZIP_SHA256`: o resultado de `sha256sum linuxx64_12201_database.zip`
3. Actions → build → Run workflow (escolher SE2 ou EE).
4. Confirmar que o pacote `oracle-12c` ficou **privado** (Packages → Package settings).

### Publicar no ghcr.io a partir da máquina local (privado)

```bash
echo "$GITHUB_TOKEN" | docker login ghcr.io -u <utilizador> --password-stdin   # token com write:packages
docker tag oracle-12c:12.2.0.1-se2 ghcr.io/<utilizador>/oracle-12c:12.2.0.1-se2
docker push ghcr.io/<utilizador>/oracle-12c:12.2.0.1-se2
```

## Problemas conhecidos

**O `dbca` falha no 1.º arranque** (`DBCA Operation failed`, ou no log: `SGA size does not meet the recommended minimum`): falta de memória. Subir `DBCA_TOTAL_MEMORY` (2048 ou mais) e garantir que o Docker tem RAM suficiente (no WSL2, `memory=` no `.wslconfig`). O log completo fica em `/u01/app/oracle/cfgtoollogs/dbca/<SID>/`:

```bash
docker cp <contentor>:/u01/app/oracle/cfgtoollogs/dbca/xe/xe.log .
```

**`ORA-12514` logo depois de recriar o contentor**: já tratado pelo entrypoint (`local_listener` e `ALTER SYSTEM REGISTER` em cada arranque). Se aparecer, ver o alert log com `docker logs`.

**O contentor sai com `ERRO: a instância não ficou OPEN`**: o `STARTUP` falhou. A causa está nas linhas anteriores do `docker logs` (alert log).

## Licença

Os scripts e o Dockerfile deste repositório estão sob [MIT](LICENSE). O Oracle Database tem a sua própria licença.
