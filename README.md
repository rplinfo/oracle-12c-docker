# Oracle Database 12.2.0.1 em Docker

[![build](https://github.com/rplinfo/oracle-12c-docker/actions/workflows/build.yml/badge.svg)](https://github.com/rplinfo/oracle-12c-docker/actions/workflows/build.yml)
[![Licença: MIT](https://img.shields.io/badge/licen%C3%A7a-MIT-blue.svg)](LICENSE)
![Oracle Database](https://img.shields.io/badge/Oracle%20Database-12.2.0.1-F80000?logo=oracle&logoColor=white)
![Oracle Linux](https://img.shields.io/badge/base-Oracle%20Linux%207-F80000)

Imagem Docker do **Oracle Database 12c Release 2 (12.2.0.1)**, Standard Edition 2 ou Enterprise Edition, pensada para desenvolvimento local e testes de integração.

É genérica: não conhece nenhum projeto. Cada projeto traz os seus próprios scripts de inicialização (SQL, shell ou dumps Data Pump).

> [!IMPORTANT]
> Projeto não oficial, sem qualquer ligação à Oracle. O Oracle Database tem licença própria e **este repositório não distribui o binário**: cada utilizador descarrega o instalador junto da Oracle e constrói a sua própria imagem.

## Índice

- [Funcionalidades](#funcionalidades)
- [Requisitos](#requisitos)
- [Construir a imagem](#construir-a-imagem)
- [Arranque rápido](#arranque-rápido)
- [Ligação](#ligação)
- [Configuração](#configuração)
- [Scripts de inicialização](#scripts-de-inicialização)
- [Persistência](#persistência)
- [Consolas web](#consolas-web)
- [Resolução de problemas](#resolução-de-problemas)
- [Build automático e registry privado](#build-automático-e-registry-privado)
- [Licença](#licença)

## Funcionalidades

- Oracle Database 12.2.0.1 SE2 ou EE sobre Oracle Linux 7, criada com o `dbca` no primeiro arranque
- BD non-CDB por omissão, com opção de CDB + PDB
- Dados persistentes num único volume. Recriar o contentor não perde dados e o arranque leva ~20 s
- Scripts de inicialização `.sql`, `.sh` e `.dmp` (import Data Pump automático), e scripts a correr em cada arranque
- Healthcheck que só passa com a instância `OPEN` e os scripts concluídos
- EM Express e APEX 5.0 opcionais, pela porta 8080
- Validação da configuração no arranque, com mensagens de erro claras
- Build multi-stage: o instalador nunca fica numa camada da imagem

## Requisitos

| Recurso | Mínimo |
|---|---|
| Docker | 20.10+ com BuildKit (Docker Desktop, Engine ou WSL2) |
| Disco | ~20 GB livres durante o build. A imagem final tem ~8 GB |
| Memória | 2 GB para a instância (`DBCA_TOTAL_MEMORY`), mais a do sistema |
| Instalador | `linuxx64_12201_database.zip` (3,2 GB), obtido junto da Oracle |

## Construir a imagem

### 1. Descarregar o instalador

O instalador é o **Oracle Database 12c Release 2 (12.2.0.1.0) para Linux x86-64** (`linuxx64_12201_database.zip`, 3,2 GB). A Oracle já não tem página de download em inglês para esta versão. Pode obter-se de duas formas, ambas com conta Oracle e aceitação da licença:

- **Oracle Software Delivery Cloud** (em inglês): <https://edelivery.oracle.com>. Pesquisar por *Oracle Database Enterprise Edition*, escolher a release 12.2.0.1.0 e a plataforma Linux x86-64. O ficheiro vem com um nome do tipo `V<número>-01.zip`: renomeá-lo para `linuxx64_12201_database.zip`.
- **Página de downloads da Oracle China** (em chinês, com o mesmo ficheiro): <https://www.oracle.com/technetwork/cn/database/enterprise-edition/downloads/oracle12c-linux-12201-3608234-zhs.html>

Confirmar a integridade do ficheiro:

```bash
sha256sum linuxx64_12201_database.zip
# 96ed97d21f15c1ac0cce3749da6c3dac7059bb60672d76b008103fc754d22dde
``` O instalador não está neste repositório porque a licença da Oracle não permite redistribuí-lo.

### 2. Construir

```bash
git clone https://github.com/rplinfo/oracle-12c-docker.git
cd oracle-12c-docker
cp ~/Downloads/linuxx64_12201_database.zip .      # o .gitignore impede que seja versionado

docker build -t oracle-12c:12.2.0.1-se2 .                                  # Standard Edition 2
docker build --build-arg ORACLE_EDITION=EE -t oracle-12c:12.2.0.1-ee .     # Enterprise Edition
```

O build demora 10 a 20 minutos, conforme a máquina.

## Arranque rápido

```bash
docker run -d --name oracle12 \
  -p 1521:1521 \
  -e ORACLE_PWD=MinhaSenha1 \
  -v oracle12_data:/u01/app/oracle/oradata \
  oracle-12c:12.2.0.1-se2

docker logs -f oracle12      # aguardar por "Database ready to use."
```

O primeiro arranque cria a base de dados e demora 3 a 5 minutos (mais ~5 com `APEX=true`). Os seguintes reaproveitam o volume e levam ~20 segundos.

Com Docker Compose:

```yaml
services:
  oracle:
    image: oracle-12c:12.2.0.1-se2
    ports:
      - "1521:1521"
    environment:
      ORACLE_PWD: MinhaSenha1
      DBCA_TOTAL_MEMORY: 4096
    volumes:
      - oracle_data:/u01/app/oracle/oradata
      - ./initdb:/docker-entrypoint-initdb.d:ro

  app:
    image: minha-app
    depends_on:
      oracle:
        condition: service_healthy

volumes:
  oracle_data:
```

Há um exemplo completo em [`examples/docker-compose.yaml`](examples/docker-compose.yaml).

## Ligação

| Parâmetro | Valor |
|---|---|
| Host | `localhost` |
| Porta | `1521` |
| SID / Service name | `xe` (ou o valor de `ORACLE_SID`) |
| Utilizador | `system`, ou `sys` como `SYSDBA` |
| Senha | valor de `ORACLE_PWD` |

```text
jdbc:oracle:thin:@localhost:1521/XE
```

```bash
docker exec -it oracle12 bash -c 'sqlplus system/"$ORACLE_PWD"@//localhost:1521/xe'
```

## Configuração

| Variável | Por omissão | Descrição |
|---|---|---|
| `ORACLE_PWD` | **obrigatória** | Senha de `SYS` e `SYSTEM` (e do administrador da PDB, em modo CDB) |
| `ORACLE_SID` | `xe` | SID e service name |
| `DBCA_TOTAL_MEMORY` | `2048` | Memória da instância, em MB (mínimo 1024) |
| `PROCESSES` | `300` | Parâmetro `processes` (mínimo 100). Se mudar num volume existente, a instância reinicia para o aplicar |
| `CHARACTER_SET` | `AL32UTF8` | Character set da base de dados |
| `CREATE_AS_CDB` | `false` | `true` cria uma CDB com uma PDB |
| `ORACLE_PDB` | `pdb1` | Nome da PDB (só com `CREATE_AS_CDB=true`) |
| `WEB_CONSOLE` | `false` | Ativa o servidor HTTP do XDB na porta 8080 (EM Express e APEX) |
| `APEX` | `false` | Instala e configura o APEX 5.0. Pode ativar-se mais tarde num volume existente |
| `APEX_ADMIN_PWD` | obrigatória com `APEX=true` | Senha do `ADMIN` do APEX. A política do APEX exige maiúscula, número e pontuação (ex.: `0Racle$`) |
| `IMPORT_FROM_VOLUME` | `false` | `true` volta a correr os scripts de inicialização em **todos** os arranques |
| `IMPDP_OPTIONS` | — | Opções extra do `impdp` para os `.dmp` (ex.: `REMAP_TABLESPACE=ORIGEM:DESTINO TABLE_EXISTS_ACTION=REPLACE`) |
| `ENABLE_OWNERSHIP_FIX` | `false` | Faz `chown` do volume e da pasta de init para o utilizador `oracle` em cada arranque |

Valores inválidos (memória ou `PROCESSES` abaixo do mínimo, APEX sem senha) fazem o contentor terminar logo, com uma mensagem a explicar o problema.

### Portas

| Porta | Serviço |
|---|---|
| `1521` | Listener (SQL*Net) |
| `8080` | EM Express e APEX (com `WEB_CONSOLE=true`) |

## Scripts de inicialização

| Pasta | Quando corre | Tipos aceites |
|---|---|---|
| `/docker-entrypoint-initdb.d` | No primeiro arranque (ou em todos, com `IMPORT_FROM_VOLUME=true`) | `.sql`, `.sh`, `.dmp` |
| `/docker-entrypoint-startdb.d` | Em **todos** os arranques, depois dos de inicialização | `.sql`, `.sh` |

Os ficheiros correm por ordem alfabética (usar prefixos como `01_`, `02_`):

- **`.sql`**: executados com o `sqlplus` como `SYSDBA`
- **`.sh`**: carregados com `source`, como `root`
- **`.dmp`**: importados com o Data Pump. O nome do ficheiro é o nome do schema: `FOO.dmp` cria o tablespace e o utilizador `FOO` (senha `ORACLE_PWD`) e importa o dump. Se o schema no dump tiver outro nome, usar `IMPDP_OPTIONS="REMAP_SCHEMA=ORIGEM:FOO"`

> [!NOTE]
> No import de um `.dmp`, o aviso `ORA-31684: Object type USER:"FOO" already exists` é esperado: o utilizador é criado antes do import.

## Persistência

Todos os dados (datafiles, redo logs, control files, spfile e password file) ficam em `/u01/app/oracle/oradata`. Basta montar esse caminho para o contentor poder ser recriado ou atualizado sem perder dados.

Para usar uma pasta do host em vez de um volume Docker, a pasta tem de pertencer ao utilizador `oracle` do contentor (uid `54321`):

```bash
sudo chown 54321:54321 /minha/pasta/oradata      # ou -e ENABLE_OWNERSHIP_FIX=true

docker run -d --name oracle12 -p 1521:1521 -e ORACLE_PWD=MinhaSenha1 \
  -v /minha/pasta/oradata:/u01/app/oracle/oradata \
  oracle-12c:12.2.0.1-se2
```

## Consolas web

Com `WEB_CONSOLE=true` e a porta 8080 publicada:

| Consola | URL | Credenciais |
|---|---|---|
| EM Express | <http://localhost:8080/em> | `sys` / `ORACLE_PWD`, como `SYSDBA` |
| APEX (com `APEX=true`) | <http://localhost:8080/apex> | workspace `INTERNAL`, utilizador `ADMIN`, senha `APEX_ADMIN_PWD` |

A consola liga ou desliga em cada arranque, conforme o valor de `WEB_CONSOLE`.

## Resolução de problemas

<details>
<summary><strong>O <code>dbca</code> falha no primeiro arranque</strong></summary>

Sintoma: `DBCA Operation failed`, ou `SGA size does not meet the recommended minimum` no log.

Causa provável: falta de memória. Subir `DBCA_TOTAL_MEMORY` (2048 ou mais) e garantir que o Docker tem RAM suficiente. No WSL2, ajustar `memory=` no `.wslconfig`. O log completo está no contentor:

```bash
docker cp oracle12:/u01/app/oracle/cfgtoollogs/dbca/xe/xe.log .
```

</details>

<details>
<summary><strong><code>ORA-12514</code> depois de recriar o contentor</strong></summary>

O entrypoint já trata disto: em cada arranque reconfigura o `local_listener` e faz `ALTER SYSTEM REGISTER`. Se o erro persistir, a causa está no alert log, que se vê com `docker logs`.

</details>

<details>
<summary><strong>O contentor termina com <code>ERRO: a instância não ficou OPEN</code></strong></summary>

O `STARTUP` falhou. A causa aparece nas linhas anteriores do `docker logs` (alert log).

</details>

<details>
<summary><strong>Permissões na pasta do host</strong></summary>

Se os datafiles estiverem numa pasta do host e o `dbca` falhar com erros de escrita, a pasta não pertence ao uid `54321`. Ver [Persistência](#persistência).

</details>

## Build automático e registry privado

Opcional: para publicar a imagem num registry próprio e usá-la na equipa sem a reconstruir em cada máquina.

> [!WARNING]
> A imagem contém o binário da Oracle. O registry tem de ser **privado**.

### GitHub Actions

O workflow [`build.yml`](.github/workflows/build.yml) descarrega o instalador de um link privado, confirma o SHA-256, constrói a imagem e publica-a no `ghcr.io` da conta dona do repositório (num fork, a tua).

1. Colocar o zip no Google Drive ou no Dropbox, partilhado com "qualquer pessoa com o link". O link nunca vai para o código.
2. Em **Settings → Secrets and variables → Actions**, configurar:
   - o secret `ORACLE_ZIP_URL`, com o link;
   - a variable `ORACLE_ZIP_SHA256`, com o resultado de `sha256sum linuxx64_12201_database.zip`.
3. Em **Actions → build → Run workflow**, escolher SE2 ou EE.
4. Confirmar que o pacote `oracle-12c` ficou **privado** em *Package settings*.

Tags publicadas: `12.2.0.1-<edição>` e `12.2.0.1-<edição>-<commit>`.

### Publicação manual

```bash
echo "$TOKEN" | docker login ghcr.io -u <utilizador> --password-stdin    # token classic com write:packages
docker tag oracle-12c:12.2.0.1-se2 ghcr.io/<utilizador>/oracle-12c:12.2.0.1-se2
docker push ghcr.io/<utilizador>/oracle-12c:12.2.0.1-se2
```

Quem consome a imagem faz `docker login ghcr.io` uma vez, com um token próprio que só tenha `read:packages`.

## Estrutura

```text
.
├── Dockerfile                  # build multi-stage (instalação silenciosa + imagem final)
├── db_inst.rsp                 # response file da instalação software-only
├── scripts/
│   ├── entrypoint.sh           # criação/arranque da BD, init scripts, APEX, consolas
│   └── healthcheck.sh
├── examples/
│   └── docker-compose.yaml
└── .github/workflows/build.yml # build e publicação no ghcr.io
```

## Licença

O código deste repositório (Dockerfile, scripts e workflow) está sob a licença [MIT](LICENSE).

O Oracle Database **não** está abrangido por essa licença. A sua utilização está sujeita aos termos da Oracle, que cada utilizador aceita ao descarregar o instalador.
