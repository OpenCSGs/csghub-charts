# LLMWiki for CSGHub

CSGHub Server 管理知识库。LLMWiki API 提供建库和内容管理，provisioner 在每次建库时创建独立的 MCP、worker 和 index-admin。CSGHub 的 EE/SaaS AIGateway 使用 KB 记录中的私有 MCP 地址代理用户查询。安装前确认所用 CSGHub 版本与许可证支持这条产品路由。[CSGHub 接口约定](https://github.com/OpenCSGs/csghub-server/blob/4354f80800b3e953a7f110572ebe94fd3daf8112/.specs/agent-llm-wiki/api.md)

## 接入一个已经运行的 LLMWiki

把下面的配置合入站点现有的父 Chart values。替换为现场的 API Service，HOST 含协议，端口单独填写。

```yaml
llmwiki:
  enabled: false
server:
  environments:
    OPENCSG_LLMWIKI_SERVER_HOST: "http://llmwiki-api.wiki.svc"
    OPENCSG_LLMWIKI_SERVER_PORT: "42000"
```

让原部署的网络策略允许 CSGHub Server 访问 API，让 AIGateway 访问动态 MCP 的命名端口 `mcp`。已有知识库可以登记已有的内部 MCP 地址。新建库时由 CSGHub 调用管理 API 并保存对应地址。两个环境变量仅用于访问管理 API。

## 安装新的 LLMWiki

**前提**：准备独立命名空间、Kubernetes NetworkPolicy 支持、适合 PRD 113 的 amd64 节点、可供 API 和动态 worker 共同访问的源文件存储，以及 PostgreSQL 15.x / pgvector 0.8.0。默认镜像已按 digest 固定。原版 provisioner 创建的动态 Pod 没有架构选择器；异构集群应通过工作负载准入策略约束该命名空间的调度。单个命名空间和同一组 PostgreSQL 实例级角色只供一个 LLMWiki 安装使用。PRD 113 会拒绝环境中以 PG 开头的变量。动态 Pod 由应用生成，若命名空间含名称以 pg 开头的 Service，需用准入配置为这些 Pod 关闭 service links，或选择独立命名空间。

以下 `site.yaml` 片段启用子 Chart，父 Chart 会为 Server 填入匹配的 API 地址。子 Chart 默认把资源安装到 release 命名空间；建议预建 `wiki` 并指定为目标。现成的 RWX 源文件卷可通过 `persistence.sourceObjects.existingClaim` 引用。只有固定在同一节点时才选 RWO 源文件卷。

```yaml
llmwiki:
  enabled: true
  targetNamespace: wiki
  database:
    name: llmwiki
    caSecret: llmwiki-db-ca
  persistence:
    sourceObjects:
      storageClass: your-rwx-storage-class
      accessMode: ReadWriteMany
      size: 5Gi
  migration:
    existingSecret: llmwiki-schema-env
    bootstrap:
      enabled: false
```

### 数据库和凭据

在目标命名空间预置下列 Secret。在线、离线和单独安装均使用相同的键。把密码交给现场 Secret 管理系统。每个连接串都应使用相应角色和正确数据库，密码中的保留字符需做 URL 编码。

| Secret 默认名 | 内容 |
| --- | --- |
| `llmwiki-db-ca` | `ca.crt`，签发数据库服务端证书的 PEM CA。 |
| `llmwiki-schema-env` | `LLM_WIKI_DATABASE_URL`，独立 schema 登录身份的 DSN。此身份拥有专用库，只获授 `llmwiki_owner`，供迁移 Job 使用。 |
| `llmwiki-api-env` | `llmwiki_backend` DSN、模型环境变量，以及稳定的 `LLM_WIKI_API_V1_CURSOR_SIGNING_KEY`（至少 32 字节，十六进制编码）。必填 `LLM_WIKI_OPENCSG_ADAPTER_BUILD_SHA`，迁移 Job 从这个 Secret 读取它以校验 embedding 适配器身份。默认 PRD 113 镜像使用 `3ef7abdc3be0fcf118d997385900dde92ae41e1a`。 |
| `llmwiki-provisioner-env` | 与 API 相同的 `llmwiki_backend` DSN。 |
| `llmwiki-worker-env` | 每库 worker 使用的 `llmwiki_worker` DSN 和动态运行环境。默认 PRD 113 的模型配置须包含 `LLM_WIKI_API_KEY`、`LLM_WIKI_OPENCSG_ADAPTER_BUILD_SHA` 和 `LLM_WIKI_RERANK_PROTOCOL`，供编译等任务使用。 |
| `llmwiki-mcp-env` | 每库 MCP 使用的 `llmwiki_mcp` DSN 和动态运行环境。默认 PRD 113 的模型配置须包含 `LLM_WIKI_API_KEY`、`LLM_WIKI_OPENCSG_ADAPTER_BUILD_SHA` 和 `LLM_WIKI_RERANK_PROTOCOL`，供查询使用。 |
| `llmwiki-index-admin-env` | `llmwiki_index_admin` DSN、动态运行环境。 |

所有运行角色 DSN 的键都是 `LLM_WIKI_DATABASE_URL`。形如 `postgresql://ROLE:ENCODED_PASSWORD@DB_SERVICE:5432/llmwiki?sslmode=verify-full&sslrootcert=/var/run/secrets/llmwiki-db/ca.crt`。服务端证书须覆盖 DSN 使用的 DNS 名称。复用 CSGHub 自带 PostgreSQL 时，需要给其配置服务端 TLS；仅提供客户端 CA 无法开启服务端 TLS。站点也可直接提供满足这些条件的外部 PostgreSQL。

若复用父 Chart 内置 PostgreSQL，可在 CSGHub 命名空间预置包含 `tls.crt` 和 `tls.key` 的 TLS Secret，然后合入以下 **父级** values。证书 SAN 须包含 DSN 主机名；示例的组号 999 须与所用镜像的 postgres 进程一致。数据库仍按现有站点的认证规则接受其他 CSGHub 客户端。已运行的共享数据库应按其变更窗口启用 TLS。

```yaml
postgresql:
  parameters:
    ssl: "on"
    ssl_cert_file: /etc/postgres-tls/tls.crt
    ssl_key_file: /etc/postgres-tls/tls.key
  podSecurityContext:
    fsGroup: 999
    fsGroupChangePolicy: OnRootMismatch
  volumes:
    - name: server-tls
      secret:
        secretName: csghub-postgres-tls
        defaultMode: 288  # 0440
  volumeMounts:
    - {name: server-tls, mountPath: /etc/postgres-tls, readOnly: true}
```

若 PostgreSQL 管理密码由现有 CSGHub 安装生成，请先以关闭 LLMWiki 的配置完成 CSGHub 安装，再通过站点的 Secret 管理流程配置 bootstrap DSN，随后启用组件。管理凭据和 TLS 已预置的站点可在同一次 Helm 安装中启用两者。

动态运行环境包含 `LLM_WIKI_ENVIRONMENT=production` 和 `LLM_WIKI_DATABASE_CA_REFERENCE=/var/run/secrets/llmwiki-db/ca.crt`。使用默认镜像的 OpenCSG 模型时，在 API、worker 和 MCP 各自的 Secret 中配置站点模型凭据 `LLM_WIKI_API_KEY`、上表所列的适配器 SHA 和 `LLM_WIKI_RERANK_PROTOCOL=opencsg_gateway_input_v1`。每个 Secret 保留对应角色的数据库 DSN。若需内网模型，通过同一份镜像向迁移、API、MCP 和 worker 提供与模型服务匹配的配置和 embedding 身份；原版 PRD 113 从镜像内的 `config.yaml` 加载 embedding 配置。切换已有知识库的 embedding 身份需要独立的数据迁移计划。

例如，可用只允许当前用户读取的本地 env 文件在预建的命名空间中创建角色 Secret；其余角色按上表分别准备。

```bash
kubectl -n wiki create secret generic llmwiki-db-ca --from-file=ca.crt=/secure/db-ca.pem
kubectl -n wiki create secret generic llmwiki-api-env --from-env-file=/secure/llmwiki-api.env
```

**已准备的数据库。** 默认跳过创建数据库和角色。DBA 在全新、专用的库中执行随包提供的 PRD 113 [bootstrap.sql](files/db/bootstrap.sql)，按角色设置运行口令，配置专用 schema 登录为数据库 owner，并单独授予其 `llmwiki_owner`。撤销 PUBLIC 的数据库权限，向 llmwiki_owner 授予专用库的 CREATE、CONNECT，向七种可登录的发布角色授予 CONNECT。schema 登录需 `LOGIN NOINHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOBYPASSRLS NOREPLICATION`。先核实八个固定角色的实例级归属；对已有业务库，核对账本、角色和 Secret 后运行迁移。

**自动初始化全新数据库。** 将 `migration.bootstrap.enabled` 设为 `true`，并用 `migration.bootstrap.adminSecret` 指定额外的管理员 Secret。其键为 `LLM_WIKI_BOOTSTRAP_ADMIN_DSN`，使用同一 TLS 主机与端口，连接维护库 `postgres`。准备好上表的 schema 和运行角色 DSN 作为新库的凭据。自动初始化的 schema 登录名可使用 wiki_schema_installer，须避开 `pg_` 和 `llmwiki_` 保留前缀。管理员需有权创建数据库、角色和 vector 扩展。首次安装完成后可在下个 Helm 版本关闭 bootstrap，并撤下管理员 Secret；保留后续迁移所需的 schema Secret。

### 构建和安装

在仓库根目录运行。依赖构建会拉取父 Chart 的其他上游依赖。LLMWiki 子包来自同一个 checkout。

```bash
helm dependency build charts/csghub
helm template csghub charts/csghub -n csghub -f site.yaml > rendered.yaml
helm upgrade --install csghub charts/csghub -n csghub --create-namespace \
  -f site.yaml --wait --wait-for-jobs --timeout 20m
```

已有 CSGHub release 应使用完整站点 values。每次 Helm 升级运行独立的迁移 Job，API 和 provisioner 等待该 revision 的 Job 成功。保留当前 Job 供重启的 Pod 查询。`llmwiki.migration.activeDeadlineSeconds` 同时限定迁移 Job 的运行时间和每个初始化容器单次等待的时间，默认 900 秒。显式设为 `null` 会取消 Job 自身的时限，初始化容器每次仍最多等待 900 秒。等待超时时，初始化容器会记录目标 Job 并报错退出，Kubernetes 可重新启动该容器。慢启动环境可调大这个时限，按需调整 Job 的 `llmwiki.migration.backoffLimit`（默认 12），并相应延长 Helm 的等待时间。已有业务集群宜使用直接 Helm 升级，以便沿用站点对 CSGHub Jobs 和 CRD 的维护流程。

**已有业务库升级到 PRD 113（迁移 `0108`）的在线预建索引。** `0108` 会在迁移事务内为 `llmwiki_content.page_revision_source_refs` 创建反向索引 `page_revision_source_refs_kb_source_rev_page_idx`。对于存量较大的已有业务库，直接由迁移 Job 建索引会持有写锁（`SHARE` 锁），并可能触发 `llmwiki.migration.activeDeadlineSeconds`（默认 900 秒）超时。建议在执行 `helm upgrade` 前，使用 `llmwiki-schema-env` 对应的 schema 登录账号在事务外（`psql` 默认自动提交模式）在线预建该索引；升级时迁移脚本中的 `CREATE INDEX IF NOT EXISTS` 会成为零锁空操作：

```sql
SET ROLE llmwiki_owner;
CREATE INDEX CONCURRENTLY IF NOT EXISTS page_revision_source_refs_kb_source_rev_page_idx
    ON llmwiki_content.page_revision_source_refs
    (kb_id, source_revision_id, page_id, revision_id);
```

用 K3s 一键脚本验证本地制品时，在目标 Linux 安装机保留这个 checkout 的 `scripts/` 目录，通过 `--chart-package` 选择已打好的父包。脚本仍会安装和配置 K3s 及其他依赖；同一个脚本在省略该参数时继续选用远端 Chart。

```bash
mkdir -p dist
helm package charts/csghub --destination dist
chart_version=$(helm show chart charts/csghub | awk '/^version:/ {print $2}')
bash scripts/quick_install.sh --domain hub.example.com \
  --chart-package "$PWD/dist/csghub-${chart_version}.tgz" \
  --extra-args "-f /secure/site.yaml --wait --wait-for-jobs --timeout 20m"
```


### 私库与离线

私库地址使用 `llmwiki.image.registry`、`repository`、`digest`，拉取 Secret 位于 LLMWiki 目标命名空间。父 Chart 的 `.tgz` 提供部署清单。需要断网安装时，在仓库根目录用 Helm 3、Python 3、PyYAML 和启用了 containerd 镜像存储的 Docker 制作包含镜像的交付包：

```bash
mkdir -p dist/offline
chart_version=$(helm show chart charts/csghub | awk '/^version:/ {print $2}')
bundle="csghub-${chart_version}-llmwiki-linux-amd64.tar"
python3 scripts/llmwiki/package_offline.py \
  --chart "dist/csghub-${chart_version}.tgz" -f docs/examples/llmwiki-site.yaml \
  --output "dist/offline/$bundle"
(cd dist/offline && sha256sum "$bundle" > "$bundle.sha256")
```

换用私库或新版时，使用现场实际的父 Chart 和 values 制包。脚本从渲染结果取得完整镜像引用，核对静态服务与每库工作负载使用同一 digest，再验证镜像内容。交付包包含父 Chart、OCI 镜像归档、镜像引用及现场说明。全套 CSGHub 离线安装另需常规基础包；两个制品可合并交付。逐节点导入、核验及合包命令见仓库 [断网安装说明](../../scripts/llmwiki/OFFLINE.md)，交付包内也有 `OFFLINE.md`。

### 验收与卸载

1. 确认迁移 Job 完成、API 就绪、provisioner 正常运行。用 CSGHub 账号创建 `type=llmwiki` 的 KB；检查动态 MCP 和内容工作负载就绪。
2. 上传含唯一事实的合成文档，编译到 Active，从 CSGHub 返回的公开 `metadata.mcp_endpoint_url` 查询，核对 KB、generation 和来源。验证无权限账号和无关 Pod 不能访问。另建一个 KB 可验证对新 MCP 自动生效的网络策略。
3. 升级一次后检查迁移重入、原 KB 地址、原件和查询结果。公开规格中的 AIGateway 会移除用户的 Authorization，要求额外上游 Bearer 的现场需提供与现有身份体系相匹配的服务间凭据。
4. 停用或卸载前，先通过应用流程暂停各 KB，检查动态副本状态。provisioner 创建的每库 Deployment 和 Service 独立于 Helm。Chart 保留源文件和审计 PVC，以及拒绝动态 MCP 入站的底层 NetworkPolicy。授权调用方的策略随组件移除；已有数据库、Secret 和独立命名空间由现场管理。复装时可通过 `existingClaim` 引用保留的卷。决定清退动态资源或撤除保留策略前，核对所有 KB 和数据备份。

默认 API 入站来自 CSGHub Server，MCP 入站来自 AIGateway 和同命名空间的 provisioner。如果现场还需 Server 直接调用 MCP，设置 `networkPolicy.allowServerMcp: true`。可通过 `csghubNamespace`、`csghubInstance`、`csghubName` 匹配现场 Pod 的来源标签。若覆盖父 Chart 的 `server.name` 或 `aigateway.name`，请在 `networkPolicy.serverServiceLabel` 或 `networkPolicy.aigatewayServiceLabel` 填入对应 Pod 的 service 标签。单独安装子 Chart 时，尤其应核对 CSGHub 所在命名空间和实际 Helm release 名称。
