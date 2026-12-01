# CSGHub 的 LLMWiki 离线安装

LLMWiki 交付包包含本次安装使用的 `csghub-*.tgz`、`llmwiki-linux-amd64.oci.tar` 和 `image-ref.txt`。OCI 文件含完整镜像和所有层，供迁移 Job、API、provisioner 及后续创建的每库 MCP、worker、index-admin 共用。站点 values 和 Secret 由现场另行提供。以下 Helm 命令以 release 和命名空间均为 `csghub` 为例。

## 已有 K3s / CSGHub

在离线机上把 `bundle` 设为收到的文件名。以下示例使用本地构建的候选包。先核对随交付提供的 SHA-256，再将包解到新目录。

```bash
bundle=csghub-2.8.0-rc.2-llmwiki-linux-amd64.tar
sha256sum -c "$bundle.sha256" &&
  mkdir llmwiki-offline &&
  tar -xf "$bundle" -C llmwiki-offline &&
  cd llmwiki-offline
```

将 OCI 文件和 `image-ref.txt` 复制到**每个可调度 LLMWiki 的 amd64 节点**，在各节点本地执行：

```bash
sudo k3s ctr -n k8s.io images import llmwiki-linux-amd64.oci.tar
sudo k3s crictl inspecti "$(cat image-ref.txt)"
```

每个节点都应能按 `image-ref.txt` 中的原始 `仓库@sha256:…` 找到镜像。后续增加节点时也要导入。使用标准 containerd 的集群，可对该节点的 CRI socket 使用 `ctr -n k8s.io` 和 `crictl` 执行相同检查。离线部署沿用默认 `IfNotPresent` 拉取策略。

在部署机准备好完整站点 values、目标命名空间、Secret、TLS 数据库、共享存储和现场可达的模型服务。在站点 YAML 中设 `llmwiki.enabled: true`；镜像设置与制包时一致。同一目录只解开一份交付包，然后执行：

```bash
helm upgrade --install csghub ./csghub-*.tgz -n csghub --create-namespace \
  -f /secure/site.yaml --wait --wait-for-jobs --timeout 20m
```

## 新装完整的 CSGHub 离线环境

全新环境还需要 K3s、CSGHub 其他组件镜像和站点选用的运行时。以下命令在联网的 Linux/amd64 制包机执行。将 `bundle` 设为实际交付包路径，`csghub-site` 使用新目录。`csghub-airgap create` 会复用预先放入目录的同版本父 Chart，因此也能使用尚未发布的本地候选包。

```bash
bundle=dist/offline/csghub-2.8.0-rc.2-llmwiki-linux-amd64.tar
mkdir csghub-site
mkdir -p csghub-site/csghub/charts csghub-site/llmwiki
tar -xf "$bundle" -C csghub-site/llmwiki
chart_version=$(helm show chart csghub-site/llmwiki/csghub-*.tgz | awk '/^version:/ {print $2}')
cp "csghub-site/llmwiki/csghub-${chart_version}.tgz" csghub-site/csghub/charts/
csghub-airgap create --output "$PWD/csghub-site" --arch amd64 \
  --set "csghub.version=$chart_version" --skip tar
tar -cf csghub-site.tar csghub-site
tar -tf csghub-site.tar csghub-site/llmwiki/llmwiki-linux-amd64.oci.tar
sha256sum csghub-site.tar > csghub-site.tar.sha256
```

离线端校验并解开 `csghub-site.tar`。先按站点原流程执行 `sudo csghub-airgap deploy --input ./csghub-site` 安装基础环境，再进入 `csghub-site/llmwiki`，按上节在每个节点导入镜像、用完整站点 values 启用 LLMWiki。基础安装也需使用现场域名、存储等常规选项。

该流程适配的 [csghub-airgap 版本](https://github.com/OpenCSGs/csghub-airgap/tree/fbb212c618189a8d87a744ea8944248659504a0f) 的自动扫描会漏掉 LLMWiki 的 digest 引用，所以镜像在 `create` 之前就被放入目录，并在离线端显式导入。
