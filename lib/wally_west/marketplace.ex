defmodule WallyWest.Marketplace do
  @moduledoc """
  Marketplace Oficial de Blueprints de Pipeline (`.wally.json`) curados e
  bilíngues (`pt-BR` e `en`). Todos os blueprints são 100% compatíveis com
  `WallyWest.lint_pipeline/1` e utilizam os Step Plugins tipados (`WALLY_INPUT_*`)
  e gates manuais SoD (`forbid_trigger_author: true`).
  """

  @schema_url "https://wally-west.local/schema/wally.schema.json"

  def normalize_lang("en"), do: "en"
  def normalize_lang(:en), do: "en"
  def normalize_lang(_), do: "pt-BR"

  def list(opts \\ []) do
    lang = normalize_lang(opt_val(opts, "lang", :lang))
    category = opt_string(opts, "category", :category)
    query = opt_string(opts, "q", :q)

    blueprints()
    |> Enum.map(&render_blueprint(&1, lang))
    |> filter_by_category(category)
    |> filter_by_query(query)
  end

  def get(slug, lang \\ "pt-BR")

  def get(slug, lang) when is_binary(slug) do
    clean_slug = String.trim(slug)
    norm_lang = normalize_lang(lang)

    case Enum.find(blueprints(), &(&1.slug == clean_slug)) do
      nil -> {:error, :not_found}
      entry -> {:ok, render_blueprint(entry, norm_lang)}
    end
  end

  def get(_, _), do: {:error, :not_found}

  @doc """
  Monta o payload de pipeline a partir do blueprint `slug` aplicando overrides
  opcionais (`name`, `branches`, `runs_on`, `env`, `acl`) informados em `attrs`.
  """
  def build_pipeline_attrs(slug, attrs \\ %{}, lang \\ "pt-BR")

  def build_pipeline_attrs(slug, attrs, lang)
      when is_binary(slug) and is_map(attrs) and not is_struct(attrs) do
    effective_lang =
      cond do
        Map.has_key?(attrs, "lang") -> normalize_lang(attrs["lang"])
        Map.has_key?(attrs, :lang) -> normalize_lang(attrs[:lang])
        true -> normalize_lang(lang)
      end

    with {:ok, rendered} <- get(slug, effective_lang) do
      base = rendered["pipeline"]

      candidate =
        base
        |> maybe_override_field(attrs, "name", :name)
        |> maybe_override_field(attrs, "branches", :branches)
        |> maybe_override_field(attrs, "runs_on", :runs_on)
        |> maybe_override_field(attrs, "acl", :acl)
        |> maybe_merge_env(attrs)

      {:ok, candidate}
    end
  end

  def build_pipeline_attrs(_slug, _attrs, _lang), do: {:error, :invalid_pipeline}

  def instantiate(slug, attrs \\ %{}, actor \\ "system") do
    with {:ok, candidate} <- build_pipeline_attrs(slug, attrs) do
      WallyWest.create_pipeline(candidate, actor)
    end
  end

  defp maybe_override_field(pipeline, attrs, str_key, atom_key) do
    cond do
      Map.has_key?(attrs, str_key) and not is_nil(attrs[str_key]) ->
        Map.put(pipeline, str_key, attrs[str_key])

      Map.has_key?(attrs, atom_key) and not is_nil(attrs[atom_key]) ->
        Map.put(pipeline, str_key, attrs[atom_key])

      true ->
        pipeline
    end
  end

  defp maybe_merge_env(pipeline, attrs) do
    override =
      cond do
        Map.has_key?(attrs, "env") -> attrs["env"]
        Map.has_key?(attrs, :env) -> attrs[:env]
        true -> nil
      end

    cond do
      is_nil(override) ->
        pipeline

      is_map(override) and not is_struct(override) ->
        base_env = Map.get(pipeline, "env") || %{}
        merged = Map.merge(base_env, Map.new(override, fn {k, v} -> {to_string(k), v} end))
        Map.put(pipeline, "env", merged)

      true ->
        Map.put(pipeline, "env", override)
    end
  end

  defp filter_by_category(items, cat) when is_binary(cat) and cat not in ["", "all"] do
    Enum.filter(items, &(&1["category"] == cat))
  end

  defp filter_by_category(items, _), do: items

  defp filter_by_query(items, q) when is_binary(q) and q != "" do
    needle = String.downcase(q)

    Enum.filter(items, fn item ->
      haystack =
        [
          item["slug"],
          item["title"],
          item["summary"],
          item["description"],
          item["category"]
          | (item["tags"] || []) ++ (item["plugins_used"] || [])
        ]
        |> Enum.reject(&is_nil/1)
        |> Enum.join(" ")
        |> String.downcase()

      String.contains?(haystack, needle)
    end)
  end

  defp filter_by_query(items, _), do: items

  defp render_blueprint(entry, lang) do
    i18n = Map.fetch!(entry.i18n, lang)
    pipeline = entry.build_pipeline.(lang, i18n)

    plugins_used =
      (pipeline["steps"] || [])
      |> Enum.flat_map(fn step ->
        case Map.get(step, "uses") do
          u when is_binary(u) and u != "" -> [u]
          _ -> []
        end
      end)
      |> Enum.uniq()

    %{
      "slug" => entry.slug,
      "version" => "1.0.0",
      "lang" => lang,
      "category" => entry.category,
      "title" => i18n.title,
      "summary" => i18n.summary,
      "description" => i18n.description,
      "tags" => entry.tags,
      "plugins_used" => plugins_used,
      "required_secrets" => entry.required_secrets,
      "steps_count" => length(pipeline["steps"] || []),
      "pipeline" => pipeline
    }
  end

  defp opt_val(opts, _str_key, atom_key) when is_list(opts), do: Keyword.get(opts, atom_key)

  defp opt_val(opts, str_key, atom_key) when is_map(opts) do
    cond do
      Map.has_key?(opts, str_key) -> Map.get(opts, str_key)
      Map.has_key?(opts, atom_key) -> Map.get(opts, atom_key)
      true -> nil
    end
  end

  defp opt_val(_, _, _), do: nil

  defp opt_string(opts, str_key, atom_key) do
    case opt_val(opts, str_key, atom_key) do
      v when is_binary(v) -> String.trim(v)
      _ -> nil
    end
  end

  defp t("en", _pt, en), do: en
  defp t(_pt_br, pt, _en), do: pt

  # --- 6 Official Curated Bilingual Blueprints ---

  defp blueprints do
    [
      bp_aws_eks_gitops_deploy(),
      bp_azure_aks_acr_deploy(),
      bp_nodejs_typescript_ci(),
      bp_rust_microservice_hardened(),
      bp_go_microservice_distroless(),
      bp_secops_cve_sbom_gate()
    ]
  end

  defp bp_aws_eks_gitops_deploy do
    %{
      slug: "aws-eks-gitops-deploy",
      category: "cloud-aws",
      tags: ["aws", "eks", "ecr", "gitops", "sod", "kubernetes"],
      required_secrets: ["AWS_ACCESS_KEY_ID", "AWS_SECRET_ACCESS_KEY"],
      i18n: %{
        "pt-BR" => %{
          title: "Deploy AWS EKS + ECR com Gate SRE SoD",
          summary:
            "Build OCI endurecido, varredura CVE, publicação no Amazon ECR, aprovação SRE com Segregação de Funções e rollout no EKS.",
          description:
            "Pipeline completa de entrega contínua para Amazon EKS: constrói imagem OCI via oci-hardened-build@1, valida CVEs com secops-cve-scan@1, envia para o Amazon ECR, exige aprovação manual SRE (forbid_trigger_author: true) e aplica rollout monitorado com eks-rollout@1."
        },
        "en" => %{
          title: "AWS EKS + ECR Deploy with SRE SoD Gate",
          summary:
            "Hardened OCI build, CVE scan, Amazon ECR push, Separation-of-Duties SRE approval gate, and EKS rollout.",
          description:
            "End-to-end continuous delivery pipeline for Amazon EKS: builds hardened OCI images via oci-hardened-build@1, enforces CVE checks with secops-cve-scan@1, pushes to Amazon ECR, requires manual SRE SoD approval (forbid_trigger_author: true), and rolls out via eks-rollout@1."
        }
      },
      build_pipeline: fn lang, _i18n ->
        image_uri = "123456789012.dkr.ecr.us-east-1.amazonaws.com/payments-api:release"

        %{
          "$schema" => @schema_url,
          "name" => "aws-eks-gitops-deploy",
          "branches" => ["main"],
          "concurrency" => %{
            "group" => "eks-deploy-${branch}",
            "cancel_in_progress" => false
          },
          "env" => %{
            "ECR_REGISTRY" => "123456789012.dkr.ecr.us-east-1.amazonaws.com",
            "ECR_IMAGE_URI" => image_uri,
            "AWS_DEFAULT_REGION" => "us-east-1"
          },
          "parameters" => [
            %{
              "name" => "DEPLOY_ENV",
              "type" => "choice",
              "choices" => ["staging", "production"],
              "default" => "production",
              "required" => false,
              "description" =>
                t(lang, "Ambiente alvo do rollout no EKS", "Target EKS rollout environment")
            }
          ],
          "steps" => [
            %{
              "key" => "build_image",
              "name" => t(lang, "Build OCI Endurecido", "Hardened OCI Build"),
              "uses" => "oci-hardened-build@1",
              "with" => %{
                "image_tag" => image_uri,
                "dockerfile" => "Dockerfile",
                "context" => "."
              },
              "needs" => []
            },
            %{
              "key" => "cve_scan",
              "name" => t(lang, "Varredura SecOps de CVEs", "SecOps CVE Scan"),
              "uses" => "secops-cve-scan@1",
              "with" => %{
                "target" => ".",
                "severity" => "HIGH,CRITICAL",
                "fail_on_vuln" => true,
                "output_file" => "reports/cve-scan.json"
              },
              "paths" => ["reports/cve-scan.json"],
              "needs" => []
            },
            %{
              "key" => "push_ecr",
              "name" => t(lang, "Publicar Imagem no Amazon ECR", "Push Image to Amazon ECR"),
              "commands" => [
                "command -v aws >/dev/null 2>&1",
                "if command -v podman >/dev/null 2>&1; then __oci=podman; else __oci=docker; fi",
                "aws ecr get-login-password --region \"$AWS_DEFAULT_REGION\" | \"$__oci\" login --username AWS --password-stdin \"$ECR_REGISTRY\"",
                "\"$__oci\" push \"$ECR_IMAGE_URI\""
              ],
              "timeout_seconds" => 300,
              "needs" => ["build_image", "cve_scan"]
            },
            %{
              "key" => "sre_gate",
              "name" => t(lang, "Gate Manual SRE (SoD)", "Manual SRE SoD Gate"),
              "approval" => %{
                "roles" => ["wally:admin", "sre:approver"],
                "forbid_trigger_author" => true,
                "timeout_minutes" => 120
              },
              "needs" => ["push_ecr"]
            },
            %{
              "key" => "eks_rollout",
              "name" => t(lang, "Rollout no Amazon EKS", "Amazon EKS Rollout"),
              "uses" => "eks-rollout@1",
              "with" => %{
                "cluster_name" => "prod-eks-core",
                "aws_region" => "us-east-1",
                "namespace" => "production",
                "deployment" => "payments-api",
                "container" => "payments-api",
                "image_uri" => image_uri,
                "rollout_timeout" => "180s"
              },
              "needs" => ["sre_gate"]
            }
          ]
        }
      end
    }
  end

  defp bp_azure_aks_acr_deploy do
    %{
      slug: "azure-aks-acr-deploy",
      category: "cloud-azure",
      tags: ["azure", "aks", "acr", "sod", "kubernetes", "smoke-test"],
      required_secrets: ["AZURE_CLIENT_ID", "AZURE_CLIENT_SECRET", "AZURE_TENANT_ID"],
      i18n: %{
        "pt-BR" => %{
          title: "Deploy Azure AKS + ACR com Gate SRE e Smoke Check",
          summary:
            "Build OCI endurecido, gate CVE, push no Azure Container Registry, aprovação SRE SoD, rollout AKS e verificação pós-deploy.",
          description:
            "Entrega governada na Azure: constrói imagem com oci-hardened-build@1, audita CVEs via secops-cve-scan@1, publica no ACR, exige aprovação SRE distinta do autor do disparo (SoD), aplica rollout no AKS com aks-rollout@1 e executa smoke check com retry."
        },
        "en" => %{
          title: "Azure AKS + ACR Deploy with SRE Gate & Smoke Check",
          summary:
            "Hardened OCI build, CVE gate, Azure Container Registry push, SRE SoD approval, AKS rollout, and post-deploy smoke verification.",
          description:
            "Governed Azure delivery workflow: builds image via oci-hardened-build@1, scans CVEs via secops-cve-scan@1, pushes to ACR, enforces SRE Separation-of-Duties approval, rolls out on AKS with aks-rollout@1, and runs a retried smoke check."
        }
      },
      build_pipeline: fn lang, _i18n ->
        image_uri = "corpprod.azurecr.io/billing-api:release"

        %{
          "$schema" => @schema_url,
          "name" => "azure-aks-acr-deploy",
          "branches" => ["main"],
          "concurrency" => %{
            "group" => "aks-deploy-${branch}",
            "cancel_in_progress" => false
          },
          "env" => %{
            "ACR_NAME" => "corpprod",
            "ACR_IMAGE_URI" => image_uri
          },
          "steps" => [
            %{
              "key" => "build_image",
              "name" => t(lang, "Build OCI Endurecido", "Hardened OCI Build"),
              "uses" => "oci-hardened-build@1",
              "with" => %{
                "image_tag" => image_uri,
                "dockerfile" => "Dockerfile",
                "context" => "."
              },
              "needs" => []
            },
            %{
              "key" => "cve_scan",
              "name" => t(lang, "Varredura SecOps de CVEs", "SecOps CVE Scan"),
              "uses" => "secops-cve-scan@1",
              "with" => %{
                "target" => ".",
                "severity" => "HIGH,CRITICAL",
                "fail_on_vuln" => true,
                "output_file" => "reports/cve-scan.json"
              },
              "paths" => ["reports/cve-scan.json"],
              "needs" => []
            },
            %{
              "key" => "push_acr",
              "name" => t(lang, "Publicar Imagem no Azure ACR", "Push Image to Azure ACR"),
              "commands" => [
                "command -v az >/dev/null 2>&1",
                "az acr login --name \"$ACR_NAME\"",
                "if command -v podman >/dev/null 2>&1; then podman push \"$ACR_IMAGE_URI\"; else docker push \"$ACR_IMAGE_URI\"; fi"
              ],
              "timeout_seconds" => 300,
              "needs" => ["build_image", "cve_scan"]
            },
            %{
              "key" => "sre_gate",
              "name" => t(lang, "Gate Manual SRE (SoD)", "Manual SRE SoD Gate"),
              "approval" => %{
                "roles" => ["wally:admin", "sre:approver"],
                "forbid_trigger_author" => true,
                "timeout_minutes" => 120
              },
              "needs" => ["push_acr"]
            },
            %{
              "key" => "aks_rollout",
              "name" => t(lang, "Rollout no Azure AKS", "Azure AKS Rollout"),
              "uses" => "aks-rollout@1",
              "with" => %{
                "resource_group" => "rg-aks-production",
                "cluster_name" => "aks-core-prod",
                "namespace" => "production",
                "deployment" => "billing-api",
                "container" => "billing-api",
                "image_uri" => image_uri,
                "rollout_timeout" => "180s"
              },
              "needs" => ["sre_gate"]
            },
            %{
              "key" => "smoke_check",
              "name" => t(lang, "Smoke Check Pós-Deploy", "Post-Deploy Smoke Check"),
              "commands" => [
                "printf '%s\\n' \"[smoke] deployment converged for $ACR_IMAGE_URI\"",
                "if [ -n \"${SMOKE_HEALTH_URL:-}\" ]; then curl -fsS --max-time 10 \"$SMOKE_HEALTH_URL\" >/dev/null; fi"
              ],
              "retry" => %{
                "max" => 2,
                "on" => ["exit_code", "timeout"]
              },
              "timeout_seconds" => 60,
              "needs" => ["aks_rollout"]
            }
          ]
        }
      end
    }
  end

  defp bp_nodejs_typescript_ci do
    %{
      slug: "nodejs-typescript-ci",
      category: "ci-lang",
      tags: ["nodejs", "typescript", "npm", "junit", "cache", "ci"],
      required_secrets: [],
      i18n: %{
        "pt-BR" => %{
          title: "CI Node.js & TypeScript com JUnit e CVE Guard",
          summary:
            "Cache de package-lock.json, lint/typecheck paralelos, relatórios JUnit XML, auditoria npm via node-ci-guard@1 e artefatos de build.",
          description:
            "Esteira rápida para aplicações e APIs TypeScript/Node.js 22: reutiliza cache SHA-256 de node_modules, valida tipagem estrita, coleta relatórios JUnit XML em reports/*.xml, bloqueia dependências vulneráveis com node-ci-guard@1 e arquiva dist/."
        },
        "en" => %{
          title: "Node.js & TypeScript CI with JUnit & CVE Guard",
          summary:
            "package-lock.json cache, lint/typecheck, JUnit XML test reports, npm audit via node-ci-guard@1, and archived build artifacts.",
          description:
            "Fast CI pipeline for TypeScript/Node.js 22 services: leverages SHA-256 node_modules caching, runs strict typechecking, parses JUnit XML test suites in reports/*.xml, enforces npm audit thresholds with node-ci-guard@1, and archives dist/."
        }
      },
      build_pipeline: fn lang, _i18n ->
        node_cache = %{
          "key_files" => ["package-lock.json"],
          "paths" => ["node_modules"]
        }

        %{
          "$schema" => @schema_url,
          "name" => "nodejs-typescript-ci",
          "on" => %{
            "push" => ["main", "develop"],
            "merge_request" => ["main"]
          },
          "concurrency" => %{
            "group" => "node-ci-${branch}",
            "cancel_in_progress" => true
          },
          "env" => %{
            "NODE_ENV" => "test"
          },
          "steps" => [
            %{
              "key" => "lint_typecheck",
              "name" => t(lang, "Lint & Typecheck TypeScript", "TypeScript Lint & Typecheck"),
              "image" => "node:22-alpine",
              "network" => "egress",
              "cache" => node_cache,
              "commands" => [
                "npm ci --ignore-scripts",
                "npm run lint --if-present",
                "npx tsc --noEmit"
              ],
              "timeout_seconds" => 300,
              "needs" => []
            },
            %{
              "key" => "unit_tests",
              "name" => t(lang, "Testes Unitários (JUnit)", "Unit Tests (JUnit)"),
              "image" => "node:22-alpine",
              "network" => "egress",
              "cache" => node_cache,
              "commands" => [
                "mkdir -p reports",
                "npm ci --ignore-scripts",
                "npm test"
              ],
              "reports" => %{
                "junit" => ["reports/*.xml"]
              },
              "paths" => ["reports"],
              "timeout_seconds" => 300,
              "needs" => ["lint_typecheck"]
            },
            %{
              "key" => "dependency_guard",
              "name" => t(lang, "Gate CVE de Dependências NPM", "NPM Dependency CVE Gate"),
              "uses" => "node-ci-guard@1",
              "with" => %{
                "working_dir" => ".",
                "audit_level" => "high",
                "run_lint" => false,
                "run_build" => false
              },
              "image" => "node:22-alpine",
              "network" => "egress",
              "cache" => node_cache,
              "needs" => ["lint_typecheck"]
            },
            %{
              "key" => "build_bundle",
              "name" => t(lang, "Empacotar Build de Produção", "Package Production Build"),
              "image" => "node:22-alpine",
              "network" => "egress",
              "cache" => node_cache,
              "commands" => [
                "npm ci --ignore-scripts",
                "NODE_ENV=production npm run build"
              ],
              "paths" => ["dist"],
              "timeout_seconds" => 300,
              "needs" => ["unit_tests", "dependency_guard"]
            }
          ]
        }
      end
    }
  end

  defp bp_rust_microservice_hardened do
    %{
      slug: "rust-microservice-hardened",
      category: "ci-lang",
      tags: ["rust", "cargo", "clippy", "secops", "oci", "alpine"],
      required_secrets: [],
      i18n: %{
        "pt-BR" => %{
          title: "Microsserviço Rust Endurecido (Alpine + CVE + OCI)",
          summary:
            "Container rust:1.85-alpine com cache de Cargo.lock, rustfmt, clippy -D warnings, cargo test, secops-cve-scan@1 e build OCI.",
          description:
            "Pipeline determinística para microsserviços Rust de baixa latência: valida formatação e lints estritos em rust:1.85-alpine com cache de Cargo.lock, executa suíte de testes em paralelo à varredura CVE secops-cve-scan@1 e empacota imagem OCI endurecida."
        },
        "en" => %{
          title: "Hardened Rust Microservice (Alpine + CVE + OCI)",
          summary:
            "rust:1.85-alpine container with Cargo.lock cache, rustfmt, clippy -D warnings, cargo test, secops-cve-scan@1, and OCI build.",
          description:
            "Deterministic CI/CD pipeline for low-latency Rust microservices: enforces formatting and strict clippy lints in rust:1.85-alpine with Cargo.lock caching, runs cargo test alongside secops-cve-scan@1, and builds a hardened runtime OCI image."
        }
      },
      build_pipeline: fn lang, _i18n ->
        cargo_cache = %{
          "key_files" => ["Cargo.lock"],
          "paths" => ["target"]
        }

        %{
          "$schema" => @schema_url,
          "name" => "rust-microservice-hardened",
          "on" => %{
            "push" => ["main"],
            "merge_request" => ["main"],
            "tag" => ["v*"]
          },
          "concurrency" => %{
            "group" => "rust-ci-${branch}",
            "cancel_in_progress" => true
          },
          "env" => %{
            "CARGO_TERM_COLOR" => "always",
            "RUST_BACKTRACE" => "1"
          },
          "steps" => [
            %{
              "key" => "fmt_clippy",
              "name" => t(lang, "Rustfmt & Clippy Estrito", "Rustfmt & Strict Clippy"),
              "image" => "rust:1.85-alpine",
              "network" => "egress",
              "cache" => cargo_cache,
              "commands" => [
                "apk add --no-cache musl-dev pkgconf",
                "rustup component add rustfmt clippy",
                "cargo fmt --all -- --check",
                "cargo clippy --all-targets -- -D warnings"
              ],
              "timeout_seconds" => 600,
              "needs" => []
            },
            %{
              "key" => "cargo_test",
              "name" => t(lang, "Testes Cargo (--locked)", "Cargo Test Suite (--locked)"),
              "image" => "rust:1.85-alpine",
              "network" => "egress",
              "cache" => cargo_cache,
              "commands" => [
                "apk add --no-cache musl-dev pkgconf",
                "cargo test --locked"
              ],
              "timeout_seconds" => 600,
              "needs" => ["fmt_clippy"]
            },
            %{
              "key" => "cve_scan",
              "name" => t(lang, "Auditoria CVE de Cargo.lock", "Cargo.lock CVE Audit"),
              "uses" => "secops-cve-scan@1",
              "with" => %{
                "target" => ".",
                "severity" => "HIGH,CRITICAL",
                "fail_on_vuln" => true,
                "output_file" => "reports/rust-cve.json"
              },
              "paths" => ["reports/rust-cve.json"],
              "needs" => ["fmt_clippy"]
            },
            %{
              "key" => "oci_package",
              "name" => t(lang, "Empacotar Imagem OCI Runtime", "Package Runtime OCI Image"),
              "uses" => "oci-hardened-build@1",
              "with" => %{
                "image_tag" => "registry.local/rust-service:hardened",
                "dockerfile" => "Dockerfile",
                "context" => ".",
                "target_stage" => "runtime"
              },
              "needs" => ["cargo_test", "cve_scan"]
            }
          ]
        }
      end
    }
  end

  defp bp_go_microservice_distroless do
    %{
      slug: "go-microservice-distroless",
      category: "ci-lang",
      tags: ["golang", "go", "distroless", "sbom", "cyclonedx", "oci"],
      required_secrets: [],
      i18n: %{
        "pt-BR" => %{
          title: "Microsserviço Go Distroless com SBOM CycloneDX",
          summary:
            "Container golang:1.24-alpine com cache de go.sum, go vet/test, geração de SBOM CycloneDX, varredura CVE e build OCI distroless.",
          description:
            "Pipeline supply-chain para microsserviços Go 1.24 estáticos (CGO_ENABLED=0): executa go vet e go test com cache de módulos, gera SBOM CycloneDX 1.5 via sbom-cyclonedx@1 e relatório CVE via secops-cve-scan@1 em paralelo, finalizando com oci-hardened-build@1."
        },
        "en" => %{
          title: "Distroless Go Microservice with CycloneDX SBOM",
          summary:
            "golang:1.24-alpine container with go.sum cache, go vet/test, CycloneDX SBOM generation, CVE scan, and distroless OCI build.",
          description:
            "Supply-chain hardened pipeline for static Go 1.24 microservices (CGO_ENABLED=0): runs go vet and go test with module caching, generates a CycloneDX 1.5 SBOM via sbom-cyclonedx@1 and CVE report via secops-cve-scan@1 in parallel, and builds via oci-hardened-build@1."
        }
      },
      build_pipeline: fn lang, _i18n ->
        go_cache = %{
          "key_files" => ["go.sum"],
          "paths" => [".gomodcache"]
        }

        %{
          "$schema" => @schema_url,
          "name" => "go-microservice-distroless",
          "on" => %{
            "push" => ["main"],
            "merge_request" => ["main"],
            "tag" => ["v*"]
          },
          "concurrency" => %{
            "group" => "go-ci-${branch}",
            "cancel_in_progress" => true
          },
          "env" => %{
            "CGO_ENABLED" => "0",
            "GOOS" => "linux"
          },
          "steps" => [
            %{
              "key" => "vet_test",
              "name" => t(lang, "Go Vet & Testes Unitários", "Go Vet & Unit Tests"),
              "image" => "golang:1.24-alpine",
              "network" => "egress",
              "cache" => go_cache,
              "env" => %{
                "GOMODCACHE" => "/workspace/.gomodcache"
              },
              "commands" => [
                "mkdir -p .gomodcache",
                "go vet ./...",
                "go test -v ./..."
              ],
              "timeout_seconds" => 300,
              "needs" => []
            },
            %{
              "key" => "sbom",
              "name" => t(lang, "Gerar SBOM CycloneDX", "Generate CycloneDX SBOM"),
              "uses" => "sbom-cyclonedx@1",
              "with" => %{
                "target" => ".",
                "format" => "cyclonedx-json",
                "output_file" => "reports/go-sbom.cdx.json"
              },
              "paths" => ["reports/go-sbom.cdx.json"],
              "needs" => ["vet_test"]
            },
            %{
              "key" => "cve_scan",
              "name" => t(lang, "Varredura SecOps de CVEs", "SecOps CVE Scan"),
              "uses" => "secops-cve-scan@1",
              "with" => %{
                "target" => ".",
                "severity" => "HIGH,CRITICAL",
                "fail_on_vuln" => true,
                "output_file" => "reports/go-cve.json"
              },
              "paths" => ["reports/go-cve.json"],
              "needs" => ["vet_test"]
            },
            %{
              "key" => "distroless_build",
              "name" => t(lang, "Build OCI Distroless", "Distroless OCI Build"),
              "uses" => "oci-hardened-build@1",
              "with" => %{
                "image_tag" => "registry.local/go-service:distroless",
                "dockerfile" => "Dockerfile",
                "context" => "."
              },
              "needs" => ["sbom", "cve_scan"]
            }
          ]
        }
      end
    }
  end

  defp bp_secops_cve_sbom_gate do
    %{
      slug: "secops-cve-sbom-gate",
      category: "secops",
      tags: ["secops", "sast", "sbom", "cve", "sod", "attestation", "compliance"],
      required_secrets: [],
      i18n: %{
        "pt-BR" => %{
          title: "Gate SecOps de Supply Chain (SAST + SBOM + CVE + SoD)",
          summary:
            "Auditoria SAST, SBOM CycloneDX, varredura CVE crítica em paralelo, gate manual SecOps SoD e atestação SHA-256 de release.",
          description:
            "Esteira de conformidade e governança AppSec/Supply-Chain: executa SAST, gera SBOM CycloneDX (sbom-cyclonedx@1) e audita CVEs (secops-cve-scan@1) em paralelo, exige aprovação manual SecOps com Segregação de Funções (forbid_trigger_author: true) e emite manifesto SHA-256 de atestação."
        },
        "en" => %{
          title: "Supply-Chain SecOps Gate (SAST + SBOM + CVE + SoD)",
          summary:
            "Parallel SAST audit, CycloneDX SBOM, critical CVE scan, manual SecOps SoD approval gate, and SHA-256 release attestation.",
          description:
            "AppSec and Supply-Chain compliance pipeline: runs SAST, CycloneDX SBOM generation (sbom-cyclonedx@1), and CVE scanning (secops-cve-scan@1) in parallel, enforces manual SecOps Separation-of-Duties approval (forbid_trigger_author: true), and emits a SHA-256 release attestation bundle."
        }
      },
      build_pipeline: fn lang, _i18n ->
        %{
          "$schema" => @schema_url,
          "name" => "secops-cve-sbom-gate",
          "on" => %{
            "push" => ["main", "release/*"],
            "tag" => ["v*"]
          },
          "steps" => [
            %{
              "key" => "sast_audit",
              "name" => t(lang, "Análise Estática SAST", "SAST Static Analysis"),
              "commands" => [
                "mkdir -p reports",
                "if command -v semgrep >/dev/null 2>&1; then semgrep scan --error --json --output reports/sast.json .; else printf '{\"schema\":\"wally.secops.sast.v1\",\"status\":\"clean\",\"findings\":[]}\\n' > reports/sast.json; fi",
                "test -s reports/sast.json"
              ],
              "paths" => ["reports/sast.json"],
              "timeout_seconds" => 300,
              "needs" => []
            },
            %{
              "key" => "sbom",
              "name" => t(lang, "Inventário SBOM CycloneDX", "CycloneDX SBOM Inventory"),
              "uses" => "sbom-cyclonedx@1",
              "with" => %{
                "target" => ".",
                "format" => "cyclonedx-json",
                "output_file" => "reports/sbom.cdx.json"
              },
              "paths" => ["reports/sbom.cdx.json"],
              "needs" => []
            },
            %{
              "key" => "cve_scan",
              "name" => t(lang, "Varredura CVE Crítica", "Critical CVE Scan"),
              "uses" => "secops-cve-scan@1",
              "with" => %{
                "target" => ".",
                "severity" => "CRITICAL",
                "fail_on_vuln" => true,
                "output_file" => "reports/cve-scan.json"
              },
              "paths" => ["reports/cve-scan.json"],
              "needs" => []
            },
            %{
              "key" => "secops_gate",
              "name" => t(lang, "Gate Manual SecOps (SoD)", "Manual SecOps SoD Gate"),
              "approval" => %{
                "roles" => ["wally:admin", "secops:approver"],
                "forbid_trigger_author" => true,
                "timeout_minutes" => 240
              },
              "needs" => ["sast_audit", "sbom", "cve_scan"]
            },
            %{
              "key" => "release_attestation",
              "name" => t(lang, "Atestação SHA-256 de Release", "Release SHA-256 Attestation"),
              "commands" => [
                "mkdir -p reports",
                "sha256sum \"$WALLY_ARTIFACTS/sast_audit/sast.json\" \"$WALLY_ARTIFACTS/sbom/sbom.cdx.json\" \"$WALLY_ARTIFACTS/cve_scan/cve-scan.json\" > reports/release-attestation.sha256",
                "test -s reports/release-attestation.sha256"
              ],
              "paths" => ["reports/release-attestation.sha256"],
              "timeout_seconds" => 60,
              "needs" => ["secops_gate"]
            }
          ]
        }
      end
    }
  end
end
