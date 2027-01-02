defmodule WallyWest.OpenApi do
  @moduledoc """
  Especificação OpenAPI 3.1.0 embarcada (`GET /api/v1/openapi.json`) para
  descoberta automática por portais BFF (ex.: Aegis ADP) e clientes S2S/CLI,
  tanto em modo standalone quanto em modo headless (`WALLY_SERVE_UI=false`).
  """

  def spec do
    ui_mode = if(WallyWest.serve_ui?(), do: "standalone", else: "headless")

    %{
      "openapi" => "3.1.0",
      "x-wally-ui-mode" => ui_mode,
      "info" => %{
        "title" => "Wally West DAG Pipeline Runner API",
        "version" => WallyWest.version(),
        "summary" =>
          "Motor single-node de pipelines DAG com cofre AES-256-GCM, runtime shell/OCI e RBAC Salus IAM.",
        "license" => %{
          "name" => "Apache-2.0",
          "identifier" => "Apache-2.0"
        }
      },
      "servers" => [
        %{
          "url" => "/",
          "description" => "Instância Wally West ativa (#{ui_mode})"
        }
      ],
      "security" => [
        %{"BearerAuth" => []},
        %{"SalusSessionCookie" => []}
      ],
      "components" => %{
        "securitySchemes" => %{
          "BearerAuth" => %{
            "type" => "http",
            "scheme" => "bearer",
            "bearerFormat" => "WALLY_ADMIN_TOKEN | Salus EdDSA / SovereignHybridPQC",
            "description" =>
              "Autenticação S2S/CLI via WALLY_ADMIN_TOKEN, JWT Salus Ed25519 ou token composto PQC."
          },
          "SalusSessionCookie" => %{
            "type" => "apiKey",
            "in" => "cookie",
            "name" => "wally_salus_sid",
            "description" =>
              "Phantom session cookie HttpOnly SameSite=Strict (desativável com WALLY_COOKIE_AUTH_ENABLED=false)."
          },
          "RunnerBearerAuth" => %{
            "type" => "http",
            "scheme" => "bearer",
            "bearerFormat" => "wally_rnr_*",
            "description" =>
              "Token S2S dedicado de agente Runner (persistido apenas como hash SHA-256 no DETS; zero acesso administrativo)."
          },
          "RunnerBootstrapAuth" => %{
            "type" => "http",
            "scheme" => "bearer",
            "bearerFormat" => "WALLY_RUNNER_BOOTSTRAP_TOKEN (>= 16 bytes)",
            "description" =>
              "Token de auto-enrollment exclusivo para POST /api/v1/runners/enroll (zero acesso administrativo ou de lease)."
          },
          "pluginKey" => %{
            "type" => "http",
            "scheme" => "bearer",
            "bearerFormat" => "wally_plg",
            "description" =>
              "API key opaca de backend de plugin (`wally_plg_<prefix8>_<secret>`), com suporte opcional a `X-Wally-On-Behalf-Of`."
          }
        },
        "schemas" => %{
          "ErrorResponse" => %{
            "type" => "object",
            "required" => ["error"],
            "properties" => %{
              "error" => %{"type" => "string"},
              "detail" => %{"type" => "string"}
            }
          },
          "ReadyResponse" => %{
            "type" => "object",
            "required" => ["status", "service", "version", "role", "dets_ok", "processes_ok"],
            "properties" => %{
              "status" => %{"type" => "string", "enum" => ["ready", "not_ready"]},
              "service" => %{"type" => "string"},
              "version" => %{"type" => "string"},
              "role" => %{"type" => "string"},
              "dets_ok" => %{"type" => "boolean"},
              "dets" => %{
                "type" => "object",
                "additionalProperties" => %{"type" => "boolean"}
              },
              "processes_ok" => %{"type" => "boolean"},
              "s3_enabled" => %{"type" => "boolean"},
              "error" => %{"type" => "string"}
            }
          },
          "HealthResponse" => %{
            "type" => "object",
            "required" => [
              "status",
              "service",
              "version",
              "queue",
              "scheduler_slots",
              "redis",
              "serve_ui",
              "ui_mode",
              "oci_runtime",
              "notifications_configured",
              "connectors"
            ],
            "properties" => %{
              "status" => %{"type" => "string"},
              "service" => %{"type" => "string"},
              "version" => %{"type" => "string"},
              "queue" => %{"type" => "string"},
              "scheduler_slots" => %{"type" => "integer"},
              "redis" => %{"type" => "boolean"},
              "serve_ui" => %{"type" => "boolean"},
              "ui_mode" => %{"type" => "string", "enum" => ["standalone", "headless"]},
              "storage_mode" => %{"type" => "string", "enum" => ["inline", "tiered"]},
              "storage_recommended" => %{"type" => "boolean"},
              "dets_ok" => %{"type" => "boolean"},
              "s3_enabled" => %{"type" => "boolean"},
              "oci_runtime" => %{
                "type" => ["string", "null"],
                "enum" => ["podman", "docker", nil]
              },
              "notifications_configured" => %{"type" => "boolean"},
              "connectors" => %{
                "type" => "object",
                "additionalProperties" => %{"type" => "string"}
              }
            }
          },
          "PipelineInput" => %{
            "type" => "object",
            "required" => ["name", "steps"],
            "properties" => %{
              "$schema" => %{"type" => "string"},
              "name" => %{"type" => "string", "maxLength" => 80},
              "env" => %{
                "type" => "object",
                "additionalProperties" => %{"type" => "string"}
              },
              "branches" => %{"type" => "array", "items" => %{"type" => "string"}},
              "every_seconds" => %{"type" => ["integer", "null"]},
              "schedule" => %{"$ref" => "#/components/schemas/PipelineSchedule"},
              "concurrency" => %{"$ref" => "#/components/schemas/PipelineConcurrency"},
              "on" => %{"$ref" => "#/components/schemas/PipelineOn"},
              "parameters" => %{
                "type" => "array",
                "items" => %{"$ref" => "#/components/schemas/PipelineParameter"}
              },
              "keep_runs" => %{
                "type" => ["integer", "null"],
                "minimum" => 1,
                "maximum" => 200,
                "description" =>
                  "Retenção aditiva desta pipeline. Ausente mantém WALLY_RETENTION_RUNS. A poda usa o menor limite declarado e não apaga run de outra pipeline que ainda cabe na regra dela."
              },
              "keep_days" => %{
                "type" => ["integer", "null"],
                "minimum" => 1,
                "maximum" => 365,
                "description" =>
                  "Idade máxima em dias desta pipeline. Ausente mantém WALLY_RETENTION_DAYS."
              },
              "acl" => %{"$ref" => "#/components/schemas/PipelineAcl"},
              "runs_on" => %{"$ref" => "#/components/schemas/RunsOnTags"},
              "steps" => %{
                "type" => "array",
                "items" => %{"$ref" => "#/components/schemas/PipelineStep"}
              }
            }
          },
          "RunsOnTags" => %{
            "type" => ["array", "null"],
            "maxItems" => 16,
            "uniqueItems" => true,
            "description" =>
              "Lista de 0..16 tags únicas de afinidade de runner (^[a-z0-9][a-z0-9._:-]{0,31}$). Ausente, null ou [] aceita qualquer runner online. Só entra no definition_hash quando runs_on != [].",
            "items" => %{
              "type" => "string",
              "maxLength" => 32,
              "pattern" => "^[a-z0-9][a-z0-9._:-]{0,31}$"
            }
          },
          "PipelineAcl" => %{
            "type" => ["object", "null"],
            "description" =>
              "ACL aditiva. Ausente: papéis globais atuais. read e operate são listas de até 16 papéis. Com acl.read, listar e abrir exige wally:admin, iam:admin ou um papel da lista; senão a pipeline some e GET devolve 404. Com acl.operate, disparar, cancelar, retry e aprovar gate exigem admin ou um papel de operate; senão 403. Webhook assinado não exige papel.",
            "properties" => %{
              "read" => %{
                "type" => "array",
                "maxItems" => 16,
                "items" => %{"type" => "string", "maxLength" => 64}
              },
              "operate" => %{
                "type" => "array",
                "maxItems" => 16,
                "items" => %{"type" => "string", "maxLength" => 64}
              }
            }
          },
          "PipelineParameter" => %{
            "type" => "object",
            "required" => ["name", "type"],
            "description" =>
              "Parâmetro tipado da pipeline. name segue ^[A-Z][A-Z0-9_]{0,63}$ e não pode ser nome reservado de segredo. type: string, choice ou boolean. choice exige choices com 1 a 32 strings. required padrão false se houver default, true se não houver.",
            "properties" => %{
              "name" => %{"type" => "string"},
              "type" => %{"type" => "string", "enum" => ["string", "choice", "boolean"]},
              "choices" => %{
                "type" => "array",
                "minItems" => 1,
                "maxItems" => 32,
                "items" => %{"type" => "string"}
              },
              "default" => %{
                "description" =>
                  "Valor padrão. string e choice usam texto; boolean usa JSON true/false."
              },
              "required" => %{"type" => "boolean"}
            }
          },
          "TriggerInput" => %{
            "type" => "object",
            "properties" => %{
              "kind" => %{"type" => "string", "enum" => ["manual", "schedule"]},
              "revision" => %{"type" => "string"},
              "env" => %{
                "type" => "object",
                "additionalProperties" => %{"type" => "string"}
              },
              "parameters" => %{
                "type" => "object",
                "description" =>
                  "Valores dos parâmetros tipados. Ausente usa default. choice fora da lista, boolean que não seja JSON true/false, string acima de 4096 bytes ou colisão com segredo responde 422 e não cria run.",
                "additionalProperties" => true
              },
              "every_seconds" => %{"type" => "integer", "minimum" => 1}
            }
          },
          "PipelineSchedule" => %{
            "type" => ["object", "null"],
            "description" =>
              "Agenda cron aditiva. every_seconds continua aceito e não pode coexistir com schedule. cron tem 5 campos (minuto hora dia-do-mês mês dia-da-semana) com *, lista, intervalo e passo. timezone padrão America/Sao_Paulo. Sem base IANA no runtime, America/Sao_Paulo usa UTC-3 fixo. next_fire_at fica no DETS; restart não recalcula o horário já persistido. Atraso dispara uma vez e calcula o próximo.",
            "required" => ["cron"],
            "properties" => %{
              "cron" => %{
                "type" => "string",
                "description" => "Expressão de 5 campos. Ex.: 0 2 * * 1-5"
              },
              "timezone" => %{
                "type" => "string",
                "default" => "America/Sao_Paulo"
              }
            }
          },
          "PipelineOn" => %{
            "type" => ["object", "null"],
            "description" =>
              "Filtro aditivo de eventos. Ausente: a pipeline usa branches e só dispara em push. Presente: cada chave (push, merge_request, tag) lista padrões glob (*, v*). Evento fora do filtro responde 202 sem criar run. pipeline dispara esta pipeline quando a origem termina succeeded, com a mesma revision. status nesta versão só aceita success. Origem inexistente, ciclo ou profundidade acima de 8 respondem 422.",
            "properties" => %{
              "push" => %{"type" => "array", "items" => %{"type" => "string"}},
              "merge_request" => %{"type" => "array", "items" => %{"type" => "string"}},
              "tag" => %{"type" => "array", "items" => %{"type" => "string"}},
              "paths" => %{"type" => "array", "items" => %{"type" => "string"}},
              "pipeline" => %{
                "type" => "object",
                "required" => ["id", "status"],
                "properties" => %{
                  "id" => %{
                    "type" => "string",
                    "description" => "Id ou nome da pipeline de origem."
                  },
                  "status" => %{"type" => "string", "enum" => ["success"]}
                }
              }
            }
          },
          "PipelineConcurrency" => %{
            "type" => ["object", "null"],
            "description" =>
              "Grupo de concorrência. Ausente: runs seguem em paralelo. ${branch} é interpolado com a branch sanitizada da run.",
            "required" => ["group"],
            "properties" => %{
              "group" => %{
                "type" => "string",
                "minLength" => 1,
                "maxLength" => 80,
                "pattern" => "^[A-Za-z0-9$][A-Za-z0-9._/${}-]{0,79}$"
              },
              "cancel_in_progress" => %{"type" => "boolean", "default" => false}
            }
          },
          "PipelineStep" => %{
            "type" => "object",
            "required" => ["key", "name"],
            "properties" => %{
              "key" => %{"type" => "string"},
              "name" => %{"type" => "string"},
              "image" => %{
                "type" => ["string", "null"],
                "description" => "Referência OCI. Sem imagem o step roda no executor POSIX."
              },
              "commands" => %{"type" => "array", "items" => %{"type" => "string"}},
              "timeout_seconds" => %{
                "type" => "integer",
                "minimum" => 10,
                "maximum" => 86_400,
                "default" => 60,
                "description" =>
                  "Entre 10 e o teto efetivo. Sem WALLY_MAX_STEP_TIMEOUT, ou com valor inválido, abaixo de 3600 ou acima de 86400, o teto permanece 3600. O operador pode subir o teto até 86400. Valor acima do teto efetivo responde 422 INVALID_TIMEOUT."
              },
              "max_log_bytes" => %{
                "type" => "integer",
                "minimum" => 1024,
                "description" =>
                  "Opcional. Ausente: o log do job usa WALLY_MAX_LOG_BYTES (padrão 1048576). Presente: inteiro >= 1024 e <= teto global efetivo. Acima do global responde 422 INVALID_MAX_LOG_BYTES. O truncamento daquele job usa o limite do step, nunca acima do global. Para guardar 5 MiB, suba WALLY_MAX_LOG_BYTES para pelo menos 5242880 e declare max_log_bytes 5242880 no step."
              },
              "network" => %{
                "type" => "string",
                "enum" => ["none", "egress"],
                "default" => "none",
                "description" =>
                  "Só com image. Ausente ou none mantém --network=none, salvo quando o step declara services: aí o step entra na rede interna wally-svc-* junto dos services. egress sobe um proxy HTTP CONNECT no BEAM, morto no fim do step, restrito a WALLY_EGRESS_ALLOWLIST (hosts sem esquema; lista vazia não abre destino). Com services e egress, o proxy continua o único caminho previsto para fora; a rede interna sozinha não dá internet. Valor desconhecido ou egress sem image responde 422 (INVALID_NETWORK ou NETWORK_REQUIRES_IMAGE)."
              },
              "services" => %{
                "type" => "array",
                "maxItems" => 4,
                "description" =>
                  "Opcional no step. Ausente ou lista vazia: o step segue igual. Prefira services no step para o sidecar morrer com o step. Cada item exige image (mesma regra do image do step) e alias único ^[a-z][a-z0-9-]{0,31}$. No máximo 4. Sem image no step responde 422 SERVICES_REQUIRE_IMAGE. Alias inválido responde 422 INVALID_SERVICE_ALIAS. O motor cria uma rede interna por step, coloca step e services nela, não publica porta no host e não injeta os segredos do step no service. env opcional no service não herda o cofre do step. No fim do step, inclusive falha, timeout e cancelamento, containers e rede somem.",
                "items" => %{"$ref" => "#/components/schemas/StepService"}
              },
              "cache" => %{
                "type" => "object",
                "description" =>
                  "Opcional. key_files e paths são caminhos relativos no workspace (sem .., sem absoluto, sem symlink que escape). A chave é SHA-256 do conteúdo concatenado dos key_files, na ordem, mais o pipeline_id. Arquivo de chave ausente é miss e não grava. paths é restaurado depois do checkout e antes dos comandos; a gravação só ocorre se o step termina com sucesso. O teto WALLY_CACHE_MAX_BYTES (padrão 2 GiB) é global, com LRU por mtime. O restore nunca lê cache de outro pipeline_id.",
                "required" => ["key_files", "paths"],
                "properties" => %{
                  "key_files" => %{"type" => "array", "items" => %{"type" => "string"}},
                  "paths" => %{"type" => "array", "items" => %{"type" => "string"}}
                }
              },
              "approval" => %{
                "description" =>
                  "Gate manual. true ou false mantém o comportamento atual. Um objeto implica gate: roles lista papéis Salus (vazio ou ausente = qualquer aprovador com runs_operate); forbid_trigger_author impede o usuário autenticado que disparou o run; timeout_minutes inteiro de 1 a 10080. Ausente o prazo, o gate não expira. Identidade vem da sessão ou do token, não do campo actor.",
                "oneOf" => [
                  %{"type" => "boolean"},
                  %{
                    "type" => "object",
                    "properties" => %{
                      "roles" => %{
                        "type" => "array",
                        "items" => %{"type" => "string"}
                      },
                      "forbid_trigger_author" => %{"type" => "boolean", "default" => false},
                      "timeout_minutes" => %{
                        "type" => "integer",
                        "minimum" => 1,
                        "maximum" => 10_080
                      }
                    }
                  }
                ]
              },
              "retry" => %{
                "type" => "object",
                "description" =>
                  "Opcional. Sem o campo o step não retenta sozinho; POST /jobs/:id/retry continua manual. max é o número de tentativas extras depois da primeira (0 a 5). max 0 ou on vazio não retenta. on só aceita exit_code e timeout. Cancelamento humano, SUPERSEDED_BY_NEWER_RUN e gate não retentam. Cada retentativa reusa o supersede e incrementa attempt.",
                "required" => ["max", "on"],
                "properties" => %{
                  "max" => %{"type" => "integer", "minimum" => 0, "maximum" => 5},
                  "on" => %{
                    "type" => "array",
                    "items" => %{"type" => "string", "enum" => ["exit_code", "timeout"]}
                  }
                }
              },
              "reports" => %{
                "type" => "object",
                "description" =>
                  "Opcional. Sem o campo o step não lê XML. junit é lista de até 16 globs relativos ao workspace, sem .. e sem caminho absoluto. Depois do step o motor lê os XML, recusa symlink para fora, teto 2 MiB por arquivo e 2000 casos. XML ilegível marca o relatório invalid e não altera o status do step.",
                "required" => ["junit"],
                "properties" => %{
                  "junit" => %{
                    "type" => "array",
                    "minItems" => 1,
                    "maxItems" => 16,
                    "items" => %{"type" => "string"}
                  }
                }
              },
              "uses" => %{
                "type" => "string",
                "description" =>
                  "Opcional. Referência nome@versao de um Step Plugin tipado (built-in ou customizado) ou template publicado no Wally. Step com uses pode omitir commands."
              },
              "with" => %{
                "type" => "object",
                "additionalProperties" => %{
                  "type" => ["string", "number", "boolean"]
                },
                "description" =>
                  "Entradas de plugin ou template. Em plugins (kind='plugin'), cada chave é validada contra plugin.inputs e injetada em WALLY_INPUT_<NOME> sem interpolação em commands. Em templates legados, substitui ${{ with.chave }} em commands."
              },
              "env" => %{
                "type" => "object",
                "additionalProperties" => %{"type" => "string"}
              },
              "runs_on" => %{"$ref" => "#/components/schemas/RunsOnTags"}
            }
          },
          "StepService" => %{
            "type" => "object",
            "required" => ["image", "alias"],
            "properties" => %{
              "image" => %{
                "type" => "string",
                "description" => "Referência OCI com a mesma validação do image do step."
              },
              "alias" => %{
                "type" => "string",
                "pattern" => "^[a-z][a-z0-9-]{0,31}$",
                "description" => "Nome DNS na rede interna do step. Único no step."
              },
              "env" => %{
                "type" => "object",
                "additionalProperties" => %{"type" => "string"},
                "description" =>
                  "Opcional. Variáveis só do service, por exemplo POSTGRES_PASSWORD. Não recebe os segredos do step."
              }
            }
          },
          "StepTemplateInput" => %{
            "type" => "object",
            "required" => ["name", "version", "steps"],
            "properties" => %{
              "name" => %{
                "type" => "string",
                "pattern" => "^[a-z][a-z0-9-]{0,63}$"
              },
              "version" => %{"type" => "integer", "minimum" => 1},
              "steps" => %{
                "type" => "array",
                "items" => %{"$ref" => "#/components/schemas/PipelineStep"}
              }
            }
          },
          "StepTemplate" => %{
            "type" => "object",
            "required" => ["name", "version", "steps"],
            "properties" => %{
              "name" => %{"type" => "string"},
              "version" => %{"type" => "integer"},
              "steps" => %{
                "type" => "array",
                "items" => %{"$ref" => "#/components/schemas/PipelineStep"}
              }
            }
          },
          "StepPluginInputSpec" => %{
            "type" => "object",
            "required" => ["name", "type"],
            "properties" => %{
              "name" => %{
                "type" => "string",
                "pattern" => "^[a-z][a-z0-9_]{0,51}$"
              },
              "env" => %{
                "type" => "string",
                "pattern" => "^WALLY_INPUT_[A-Z][A-Z0-9_]*$"
              },
              "type" => %{
                "type" => "string",
                "enum" => ["string", "choice", "boolean", "integer", "number"]
              },
              "required" => %{"type" => "boolean"},
              "default" => %{
                "type" => ["string", "number", "boolean"]
              },
              "choices" => %{
                "type" => "array",
                "items" => %{"type" => "string"}
              },
              "pattern" => %{"type" => "string"},
              "description" => %{"type" => "string"}
            }
          },
          "StepPluginInput" => %{
            "type" => "object",
            "required" => ["name", "version", "steps"],
            "properties" => %{
              "name" => %{
                "type" => "string",
                "pattern" => "^[a-z][a-z0-9-]{0,63}$"
              },
              "version" => %{"type" => "integer", "minimum" => 1},
              "title" => %{"type" => "string", "maxLength" => 120},
              "description" => %{"type" => "string", "maxLength" => 512},
              "category" => %{"type" => "string"},
              "tags" => %{
                "type" => "array",
                "items" => %{"type" => "string"}
              },
              "inputs" => %{
                "type" => "array",
                "items" => %{"$ref" => "#/components/schemas/StepPluginInputSpec"}
              },
              "steps" => %{
                "type" => "array",
                "items" => %{"$ref" => "#/components/schemas/PipelineStep"}
              }
            }
          },
          "StepPlugin" => %{
            "type" => "object",
            "required" => [
              "ref",
              "name",
              "version",
              "kind",
              "source",
              "title",
              "category",
              "inputs",
              "steps"
            ],
            "properties" => %{
              "ref" => %{"type" => "string"},
              "name" => %{"type" => "string"},
              "version" => %{"type" => "integer"},
              "kind" => %{"type" => "string", "enum" => ["plugin"]},
              "source" => %{"type" => "string", "enum" => ["builtin", "custom"]},
              "title" => %{"type" => "string"},
              "description" => %{"type" => "string"},
              "category" => %{"type" => "string"},
              "tags" => %{"type" => "array", "items" => %{"type" => "string"}},
              "inputs" => %{
                "type" => "array",
                "items" => %{"$ref" => "#/components/schemas/StepPluginInputSpec"}
              },
              "steps_count" => %{"type" => "integer"},
              "steps" => %{
                "type" => "array",
                "items" => %{"$ref" => "#/components/schemas/PipelineStep"}
              }
            }
          },
          "MarketplaceBlueprint" => %{
            "type" => "object",
            "required" => [
              "slug",
              "version",
              "lang",
              "category",
              "title",
              "summary",
              "description",
              "pipeline"
            ],
            "properties" => %{
              "slug" => %{"type" => "string"},
              "version" => %{"type" => "string"},
              "lang" => %{"type" => "string", "enum" => ["pt-BR", "en"]},
              "category" => %{"type" => "string"},
              "title" => %{"type" => "string"},
              "summary" => %{"type" => "string"},
              "description" => %{"type" => "string"},
              "tags" => %{"type" => "array", "items" => %{"type" => "string"}},
              "plugins_used" => %{"type" => "array", "items" => %{"type" => "string"}},
              "required_secrets" => %{"type" => "array", "items" => %{"type" => "string"}},
              "steps_count" => %{"type" => "integer"},
              "pipeline" => %{"$ref" => "#/components/schemas/PipelineInput"}
            }
          },
          "MarketplaceInstantiateInput" => %{
            "type" => "object",
            "properties" => %{
              "name" => %{"type" => "string", "maxLength" => 80},
              "lang" => %{"type" => "string", "enum" => ["pt-BR", "en"]},
              "branches" => %{"type" => "array", "items" => %{"type" => "string"}},
              "runs_on" => %{"$ref" => "#/components/schemas/RunsOnTags"},
              "env" => %{
                "type" => "object",
                "additionalProperties" => %{"type" => "string"}
              },
              "acl" => %{"$ref" => "#/components/schemas/PipelineAcl"}
            }
          },
          "McpJsonRpcRequest" => %{
            "type" => "object",
            "required" => ["jsonrpc", "method"],
            "properties" => %{
              "jsonrpc" => %{"type" => "string", "enum" => ["2.0"]},
              "id" => %{"type" => ["string", "number", "null"]},
              "method" => %{"type" => "string"},
              "params" => %{"type" => "object"}
            }
          },
          "McpJsonRpcResponse" => %{
            "type" => "object",
            "required" => ["jsonrpc", "id"],
            "properties" => %{
              "jsonrpc" => %{"type" => "string", "enum" => ["2.0"]},
              "id" => %{"type" => ["string", "number", "null"]},
              "result" => %{"type" => "object"},
              "error" => %{
                "type" => "object",
                "required" => ["code", "message"],
                "properties" => %{
                  "code" => %{"type" => "integer"},
                  "message" => %{"type" => "string"},
                  "data" => %{}
                }
              }
            }
          },
          "McpConfigInput" => %{
            "type" => "object",
            "required" => ["mode"],
            "properties" => %{
              "mode" => %{
                "type" => "string",
                "enum" => ["full", "author_only", "read_only"]
              }
            }
          },
          "McpConfig" => %{
            "type" => "object",
            "required" => [
              "mode",
              "available_modes",
              "source",
              "locked",
              "locked_by_env",
              "endpoint",
              "transport",
              "protocol_versions",
              "tools_total",
              "tools_enabled_count",
              "tools"
            ],
            "properties" => %{
              "mode" => %{
                "type" => "string",
                "enum" => ["full", "author_only", "read_only"]
              },
              "available_modes" => %{
                "type" => "array",
                "items" => %{"type" => "string"}
              },
              "source" => %{
                "type" => "string",
                "enum" => ["env_locked", "ui_override", "env_default", "default"]
              },
              "locked" => %{"type" => "boolean"},
              "locked_by_env" => %{"type" => "boolean"},
              "updated_at" => %{"type" => ["string", "null"]},
              "endpoint" => %{"type" => "string"},
              "transport" => %{"type" => "string"},
              "protocol_versions" => %{
                "type" => "array",
                "items" => %{"type" => "string"}
              },
              "tools_total" => %{"type" => "integer"},
              "tools_enabled_count" => %{"type" => "integer"},
              "tools" => %{"type" => "array", "items" => %{"type" => "object"}},
              "resources_count" => %{"type" => "integer"},
              "prompts_count" => %{"type" => "integer"}
            }
          },
          "Pipeline" => %{
            "type" => "object",
            "required" => ["id", "name", "steps", "origin", "definition_hash"],
            "properties" => %{
              "id" => %{"type" => "string"},
              "name" => %{"type" => "string"},
              "env" => %{
                "type" => "object",
                "additionalProperties" => %{"type" => "string"}
              },
              "steps" => %{
                "type" => "array",
                "items" => %{"$ref" => "#/components/schemas/PipelineStep"}
              },
              "branches" => %{"type" => "array", "items" => %{"type" => "string"}},
              "every_seconds" => %{"type" => ["integer", "null"]},
              "schedule" => %{"$ref" => "#/components/schemas/PipelineSchedule"},
              "concurrency" => %{"$ref" => "#/components/schemas/PipelineConcurrency"},
              "on" => %{"$ref" => "#/components/schemas/PipelineOn"},
              "parameters" => %{
                "type" => "array",
                "items" => %{"$ref" => "#/components/schemas/PipelineParameter"},
                "description" =>
                  "Parâmetros tipados. Pipeline sem o campo devolve lista vazia e dispara como antes."
              },
              "keep_runs" => %{
                "type" => ["integer", "null"],
                "minimum" => 1,
                "maximum" => 200
              },
              "keep_days" => %{
                "type" => ["integer", "null"],
                "minimum" => 1,
                "maximum" => 365
              },
              "acl" => %{"$ref" => "#/components/schemas/PipelineAcl"},
              "runs_on" => %{"$ref" => "#/components/schemas/RunsOnTags"},
              "origin" => %{
                "type" => "string",
                "enum" => ["studio", "git"],
                "description" =>
                  "Fonte da definição. Default studio. origin=git bloqueia PUT de steps."
              },
              "provider" => %{
                "type" => ["string", "null"],
                "enum" => ["github", "gitlab", "azuredevops", "bitbucket", nil]
              },
              "repo" => %{"type" => ["string", "null"]},
              "file_path" => %{"type" => ["string", "null"]},
              "definition_hash" => %{
                "type" => "string",
                "description" =>
                  "SHA-256 hex lowercase do JSON canônico de name/steps/branches/every_seconds. concurrency, on, schedule, parameters, keep_runs, keep_days e acl entram só quando o campo está definido; runs_on entra na pipeline e nos steps somente quando runs_on != []."
              },
              "inserted_at" => %{"type" => "string"},
              "schema_version" => %{"type" => "integer"}
            }
          },
          "PipelineBindInput" => %{
            "type" => "object",
            "required" => ["origin"],
            "properties" => %{
              "origin" => %{"type" => "string", "enum" => ["studio", "git"]},
              "provider" => %{
                "type" => ["string", "null"],
                "enum" => ["github", "gitlab", "azuredevops", "bitbucket", nil]
              },
              "repo" => %{"type" => ["string", "null"]},
              "file_path" => %{
                "type" => ["string", "null"],
                "default" => ".wally.json"
              }
            }
          },
          "PipelineSyncInput" => %{
            "type" => "object",
            "properties" => %{
              "ref" => %{
                "type" => ["string", "null"],
                "description" =>
                  "Branch, tag ou commit SHA opcional para buscar o .wally.json remoto. Omitido usa o primeiro branch concreto de on.push / branches ou main."
              }
            }
          },
          "AuditEvent" => %{
            "type" => "object",
            "required" => [
              "at",
              "actor",
              "action",
              "resource",
              "resource_id",
              "before_hash",
              "after_hash"
            ],
            "properties" => %{
              "at" => %{"type" => "string", "description" => "Instante UTC ISO-8601"},
              "actor" => %{
                "description" =>
                  "Identidade da sessão ou do token (id e e-mail quando houver) ou a string system.",
                "oneOf" => [
                  %{"type" => "string", "enum" => ["system"]},
                  %{
                    "type" => "object",
                    "properties" => %{
                      "id" => %{"type" => ["string", "null"]},
                      "email" => %{"type" => ["string", "null"]}
                    }
                  }
                ]
              },
              "action" => %{"type" => "string"},
              "resource" => %{"type" => "string"},
              "resource_id" => %{"type" => "string"},
              "before_hash" => %{"type" => ["string", "null"]},
              "after_hash" => %{"type" => ["string", "null"]}
            }
          },
          "NotificationConfig" => %{
            "type" => "object",
            "properties" => %{
              "configured" => %{"type" => "boolean"},
              "enabled" => %{"type" => "boolean"},
              "kind" => %{"type" => "string", "enum" => ["webhook", "discord", "slack"]},
              "target_host" => %{"type" => ["string", "null"]},
              "url_sha256_prefix" => %{"type" => ["string", "null"]},
              "signing_secret_configured" => %{"type" => "boolean"},
              "signing_secret_sha256_prefix" => %{"type" => ["string", "null"]},
              "events" => %{"type" => "array", "items" => %{"type" => "string"}},
              "updated_at" => %{"type" => ["string", "null"]}
            }
          },
          "IamIntegrationInput" => %{
            "type" => "object",
            "required" => ["provider"],
            "properties" => %{
              "provider" => %{
                "type" => "string",
                "enum" => ["salus", "oidc", "none", "generic_oidc", "local_bearer"]
              },
              "enabled" => %{"type" => "boolean"},
              "display_name" => %{"type" => ["string", "null"]},
              "issuer_url" => %{"type" => ["string", "null"]},
              "audience" => %{"type" => ["string", "null"]},
              "tenant_slug" => %{"type" => ["string", "null"]},
              "client_id" => %{"type" => ["string", "null"]},
              "client_secret" => %{
                "type" => ["string", "null"],
                "description" =>
                  "Write-only cifrado com AES-256-GCM. Obrigatório ao trocar issuer_url ou provider quando já houver segredo persistido (422 TOKEN_REQUIRED_ON_URL_CHANGE)."
              },
              "clear_client_secret" => %{"type" => "boolean"},
              "jwks_url" => %{"type" => ["string", "null"]},
              "roles_claim" => %{"type" => ["string", "null"]},
              "required" => %{
                "type" => "boolean",
                "description" =>
                  "Se true, executa sondas pre-flight antes de ativar (422 IAM_PROBE_FAILED_BEFORE_ENFORCE)."
              }
            }
          },
          "IamIntegrationConfig" => %{
            "type" => "object",
            "required" => ["provider", "enabled", "source", "configured", "required"],
            "properties" => %{
              "provider" => %{
                "type" => "string",
                "enum" => ["salus", "oidc", "none"]
              },
              "enabled" => %{"type" => "boolean"},
              "source" => %{"type" => "string", "enum" => ["ui", "env", "none"]},
              "configured" => %{"type" => "boolean"},
              "required" => %{"type" => "boolean"},
              "display_name" => %{"type" => ["string", "null"]},
              "issuer_url" => %{"type" => ["string", "null"]},
              "audience" => %{"type" => ["string", "null"]},
              "tenant_slug" => %{"type" => ["string", "null"]},
              "client_id" => %{"type" => ["string", "null"]},
              "client_secret_configured" => %{"type" => "boolean"},
              "client_secret_sha256_prefix" => %{"type" => ["string", "null"]},
              "jwks_url" => %{"type" => ["string", "null"]},
              "roles_claim" => %{"type" => ["string", "null"]},
              "capabilities" => %{
                "type" => "object",
                "additionalProperties" => %{"type" => "boolean"}
              },
              "updated_at" => %{"type" => ["string", "null"]}
            }
          },
          "SystemUiInput" => %{
            "type" => "object",
            "required" => ["frontend_enabled"],
            "properties" => %{
              "frontend_enabled" => %{"type" => "boolean"},
              "confirm_headless" => %{
                "type" => ["string", "null"],
                "description" =>
                  "Obrigatório com valor HEADLESS ao enviar frontend_enabled=false."
              },
              "disable_cookie_auth" => %{"type" => "boolean"},
              "cookie_auth_enabled" => %{"type" => "boolean"}
            }
          },
          "SystemUiConfig" => %{
            "type" => "object",
            "required" => [
              "frontend_enabled",
              "ui_mode",
              "locked",
              "source",
              "cookie_auth_enabled",
              "s2s_ready",
              "reactivate_curl"
            ],
            "properties" => %{
              "frontend_enabled" => %{"type" => "boolean"},
              "ui_mode" => %{"type" => "string", "enum" => ["standalone", "headless"]},
              "locked" => %{"type" => "boolean"},
              "locked_by_env" => %{"type" => "boolean"},
              "source" => %{
                "type" => "string",
                "enum" => ["env_locked", "ui_override", "env_default", "default"]
              },
              "cookie_auth_enabled" => %{"type" => "boolean"},
              "s2s_ready" => %{"type" => "boolean"},
              "s2s_recovery_ready" => %{"type" => "boolean"},
              "cors_origins" => %{"type" => "array", "items" => %{"type" => "string"}},
              "reactivate_curl" => %{"type" => "string"},
              "updated_at" => %{"type" => ["string", "null"]}
            }
          },
          "SystemStorageInput" => %{
            "type" => "object",
            "properties" => %{
              "tiered_enabled" => %{"type" => "boolean"},
              "cold_archive_enabled" => %{"type" => "boolean"},
              "default_pipeline_keep_runs" => %{
                "type" => "integer",
                "minimum" => 1,
                "maximum" => 200
              },
              "compact_existing" => %{
                "type" => "boolean",
                "description" =>
                  "Quando true junto de tiered_enabled=true, compacta imediatamente os logs inline terminais existentes em .log.gz."
              }
            }
          },
          "SystemStorageConfig" => %{
            "type" => "object",
            "required" => [
              "tiered_enabled",
              "storage_mode",
              "source",
              "locked",
              "locked_by_env",
              "cold_archive_enabled",
              "default_pipeline_keep_runs",
              "s3_configured",
              "dets_size_bytes",
              "dets_limit_bytes",
              "dets_usage_pct",
              "total_runs_dispatched",
              "stored_pipelines_count",
              "stored_runs_count",
              "stored_jobs_count",
              "inline_log_jobs_count",
              "offloaded_log_jobs_count",
              "archived_runs_count",
              "archived_audit_segments_count",
              "recommendation"
            ],
            "properties" => %{
              "tiered_enabled" => %{"type" => "boolean"},
              "storage_mode" => %{"type" => "string", "enum" => ["inline", "tiered"]},
              "source" => %{
                "type" => "string",
                "enum" => ["env_locked", "ui_override", "env_default", "default"]
              },
              "locked" => %{"type" => "boolean"},
              "locked_by_env" => %{"type" => "boolean"},
              "cold_archive_enabled" => %{"type" => "boolean"},
              "default_pipeline_keep_runs" => %{
                "type" => "integer",
                "minimum" => 1,
                "maximum" => 200
              },
              "s3_configured" => %{"type" => "boolean"},
              "dets_size_bytes" => %{"type" => "integer"},
              "dets_limit_bytes" => %{"type" => "integer"},
              "dets_usage_pct" => %{"type" => "number"},
              "total_runs_dispatched" => %{"type" => "integer"},
              "stored_pipelines_count" => %{"type" => "integer"},
              "stored_runs_count" => %{"type" => "integer"},
              "stored_jobs_count" => %{"type" => "integer"},
              "inline_log_jobs_count" => %{"type" => "integer"},
              "offloaded_log_jobs_count" => %{"type" => "integer"},
              "archived_runs_count" => %{"type" => "integer"},
              "archived_audit_segments_count" => %{"type" => "integer"},
              "updated_at" => %{"type" => ["string", "null"]},
              "recommendation" => %{
                "type" => "object",
                "required" => ["should_enable", "reasons", "thresholds"],
                "properties" => %{
                  "should_enable" => %{"type" => "boolean"},
                  "reasons" => %{"type" => "array", "items" => %{"type" => "string"}},
                  "thresholds" => %{
                    "type" => "object",
                    "required" => [
                      "recommend_runs",
                      "recommend_pipelines",
                      "recommend_dets_bytes",
                      "recommend_dets_mb"
                    ],
                    "properties" => %{
                      "recommend_runs" => %{"type" => "integer"},
                      "recommend_pipelines" => %{"type" => "integer"},
                      "recommend_dets_bytes" => %{"type" => "integer"},
                      "recommend_dets_mb" => %{"type" => "integer"}
                    }
                  }
                }
              }
            }
          },
          "SystemStorageCompactResponse" => %{
            "type" => "object",
            "required" => ["compacted_jobs", "freed_bytes", "storage"],
            "properties" => %{
              "compacted_jobs" => %{"type" => "integer"},
              "freed_bytes" => %{"type" => "integer"},
              "storage" => %{"$ref" => "#/components/schemas/SystemStorageConfig"}
            }
          },
          "ArchivedRun" => %{
            "type" => "object",
            "required" => ["run_id", "pipeline_id", "status", "archived_at", "steps_summary"],
            "properties" => %{
              "run_id" => %{"type" => "string"},
              "pipeline_id" => %{"type" => "string"},
              "pipeline_name" => %{"type" => ["string", "null"]},
              "status" => %{"type" => "string"},
              "kind" => %{"type" => ["string", "null"]},
              "branch" => %{"type" => ["string", "null"]},
              "revision" => %{"type" => ["string", "null"]},
              "triggered_by" => %{"type" => ["object", "null"]},
              "started_at" => %{"type" => ["string", "null"]},
              "finished_at" => %{"type" => ["string", "null"]},
              "duration_ms" => %{"type" => ["integer", "null"]},
              "jobs_count" => %{"type" => "integer"},
              "steps_summary" => %{"type" => "array", "items" => %{"type" => "object"}},
              "archived_at" => %{"type" => "string"}
            }
          },
          "RunnerRegisterInput" => %{
            "type" => "object",
            "required" => ["name"],
            "properties" => %{
              "name" => %{"type" => "string", "minLength" => 1, "maxLength" => 80},
              "tags" => %{"$ref" => "#/components/schemas/RunsOnTags"},
              "slots" => %{"type" => "integer", "minimum" => 1, "maximum" => 64},
              "ephemeral" => %{"type" => "boolean"}
            }
          },
          "RunnerEnrollInput" => %{
            "type" => "object",
            "properties" => %{
              "name" => %{"type" => ["string", "null"], "maxLength" => 80},
              "tags" => %{"$ref" => "#/components/schemas/RunsOnTags"},
              "slots" => %{"type" => "integer", "minimum" => 1, "maximum" => 64},
              "ephemeral" => %{"type" => "boolean"},
              "hostname" => %{"type" => ["string", "null"]},
              "oci_runtime" => %{"type" => ["string", "null"]},
              "version" => %{"type" => ["string", "null"]}
            }
          },
          "RunnerUpdateInput" => %{
            "type" => "object",
            "properties" => %{
              "name" => %{"type" => "string", "minLength" => 1, "maxLength" => 80},
              "tags" => %{"$ref" => "#/components/schemas/RunsOnTags"},
              "state" => %{"type" => "string", "enum" => ["active", "draining"]}
            }
          },
          "Runner" => %{
            "type" => "object",
            "required" => ["id", "name", "kind", "status", "state", "tags", "slots"],
            "properties" => %{
              "id" => %{"type" => "string"},
              "name" => %{"type" => "string"},
              "kind" => %{"type" => "string", "enum" => ["embedded", "remote"]},
              "status" => %{"type" => "string", "enum" => ["online", "draining", "offline"]},
              "state" => %{"type" => "string", "enum" => ["active", "draining"]},
              "ephemeral" => %{"type" => "boolean"},
              "tags" => %{"type" => "array", "items" => %{"type" => "string"}},
              "slots" => %{"type" => "integer"},
              "busy_slots" => %{"type" => "integer"},
              "hostname" => %{"type" => ["string", "null"]},
              "oci_runtime" => %{"type" => ["string", "null"]},
              "version" => %{"type" => ["string", "null"]},
              "token_sha256_prefix" => %{"type" => ["string", "null"]},
              "last_heartbeat_at" => %{"type" => ["string", "null"]}
            }
          },
          "RunnerHeartbeatInput" => %{
            "type" => "object",
            "properties" => %{
              "hostname" => %{"type" => ["string", "null"]},
              "oci_runtime" => %{"type" => ["string", "null"]},
              "version" => %{"type" => ["string", "null"]},
              "slots" => %{"type" => "integer", "minimum" => 1, "maximum" => 64},
              "busy_slots" => %{"type" => "integer", "minimum" => 0},
              "active_leases" => %{"type" => "array", "items" => %{"type" => "string"}}
            }
          },
          "RunnerClaimInput" => %{
            "type" => "object",
            "properties" => %{
              "wait_ms" => %{"type" => "integer", "minimum" => 0, "maximum" => 30_000},
              "free_slots" => %{"type" => "integer", "minimum" => 1, "maximum" => 64},
              "slot_index" => %{"type" => "integer", "minimum" => 0},
              "hostname" => %{"type" => ["string", "null"]},
              "oci_runtime" => %{"type" => ["string", "null"]},
              "version" => %{"type" => ["string", "null"]}
            }
          },
          "JobExecutionBundle" => %{
            "type" => "object",
            "required" => [
              "lease_id",
              "lease_epoch",
              "job_id",
              "pipeline_id",
              "trigger_id",
              "step"
            ],
            "properties" => %{
              "lease_id" => %{"type" => "string"},
              "lease_epoch" => %{"type" => "integer", "minimum" => 1},
              "job_id" => %{"type" => "string"},
              "pipeline_id" => %{"type" => "string"},
              "trigger_id" => %{"type" => "string"},
              "step" => %{"$ref" => "#/components/schemas/PipelineStep"},
              "env" => %{
                "type" => "object",
                "additionalProperties" => %{"type" => "string"}
              },
              "scoped_secrets" => %{"type" => "array", "items" => %{"type" => "object"}},
              "pipeline_env" => %{
                "type" => "object",
                "additionalProperties" => %{"type" => "string"}
              },
              "trigger_env" => %{
                "type" => "object",
                "additionalProperties" => %{"type" => "string"}
              },
              "upstream_outputs" => %{
                "type" => "object",
                "additionalProperties" => %{
                  "type" => "object",
                  "additionalProperties" => %{"type" => "string"}
                }
              },
              "upstream_artifacts" => %{"type" => "array", "items" => %{"type" => "object"}}
            }
          },
          "RunnerLeaseLogInput" => %{
            "type" => "object",
            "required" => ["lease_epoch", "chunk"],
            "properties" => %{
              "lease_epoch" => %{"type" => "integer", "minimum" => 1},
              "chunk" => %{"type" => "string"}
            }
          },
          "RunnerLeaseFinishInput" => %{
            "type" => "object",
            "required" => ["lease_epoch", "status"],
            "properties" => %{
              "lease_epoch" => %{"type" => "integer", "minimum" => 1},
              "status" => %{
                "type" => "string",
                "enum" => ["succeeded", "failed", "cancelled"]
              },
              "exit_code" => %{"type" => ["integer", "null"]},
              "error" => %{"type" => ["string", "null"]},
              "log" => %{"type" => ["string", "null"]},
              "tests" => %{"type" => ["object", "null"]},
              "outputs" => %{
                "type" => ["object", "null"],
                "additionalProperties" => %{"type" => "string"}
              }
            }
          },
          "PluginManifest" => %{
            "type" => "object",
            "required" => ["id", "version", "sdk", "title", "permissions"],
            "additionalProperties" => false,
            "properties" => %{
              "id" => %{"type" => "string", "pattern" => "^[a-z][a-z0-9-]{1,39}$"},
              "version" => %{"type" => "string", "maxLength" => 64},
              "sdk" => %{"const" => "1"},
              "title" => %{"type" => "object"},
              "description" => %{"type" => "object"},
              "vendor" => %{"type" => "string", "maxLength" => 80},
              "homepage" => %{"type" => "string", "maxLength" => 256},
              "permissions" => %{
                "type" => "array",
                "items" => %{
                  "type" => "string",
                  "enum" => [
                    "pipelines:read",
                    "runs:read",
                    "runs:logs:read",
                    "runs:artifacts:read",
                    "runs:trigger",
                    "runners:read",
                    "events:read"
                  ]
                }
              },
              "frontend" => %{"type" => "object"},
              "backend" => %{"type" => "object"},
              "events" => %{"type" => "array", "items" => %{"type" => "string"}},
              "extensions" => %{"type" => "array", "items" => %{"type" => "object"}}
            }
          },
          "PluginSummary" => %{
            "type" => "object",
            "required" => [
              "id",
              "version",
              "state",
              "isolation",
              "permissions_requested",
              "permissions_granted",
              "pkg_sha256"
            ],
            "properties" => %{
              "id" => %{"type" => "string"},
              "version" => %{"type" => "string"},
              "state" => %{
                "type" => "string",
                "enum" => ["installed", "enabled", "disabled", "invalid"]
              },
              "bundled" => %{"type" => "boolean"},
              "pin_to_menu" => %{"type" => "boolean"},
              "needs_reconsent" => %{"type" => "boolean"},
              "reconsent_reasons" => %{"type" => "array", "items" => %{"type" => "string"}},
              "needs_credentials_rotate" => %{"type" => "boolean"},
              "title" => %{"type" => "object"},
              "description" => %{"type" => ["object", "null"]},
              "isolation" => %{"type" => "string", "enum" => ["sandboxed", "trusted"]},
              "permissions_requested" => %{"type" => "array", "items" => %{"type" => "string"}},
              "permissions_granted" => %{"type" => "array", "items" => %{"type" => "string"}},
              "pipeline_scope" => %{},
              "events" => %{"type" => "array", "items" => %{"type" => "string"}},
              "extensions" => %{"type" => "array", "items" => %{"type" => "object"}},
              "backend" => %{"type" => "object"},
              "pkg_sha256" => %{"type" => "string"},
              "installed_at" => %{"type" => "string"},
              "installed_by" => %{}
            }
          },
          "PluginRegistry" => %{
            "type" => "object",
            "required" => ["sdk", "plugins"],
            "properties" => %{
              "sdk" => %{"const" => "1"},
              "plugins" => %{"type" => "array", "items" => %{"type" => "object"}}
            }
          },
          "PluginError" => %{
            "type" => "object",
            "required" => ["error", "message"],
            "properties" => %{
              "error" => %{"type" => "string"},
              "message" => %{"type" => "string"},
              "details" => %{"type" => "array", "items" => %{"type" => "object"}}
            }
          },
          "Jwks" => %{
            "type" => "object",
            "required" => ["keys"],
            "properties" => %{
              "keys" => %{"type" => "array", "items" => %{"type" => "object"}}
            }
          }
        }
      },
      "paths" => paths()
    }
  end

  defp paths do
    %{
      "/health" => %{
        "get" =>
          json_op("observability", "getHealth", "Liveness e metadados do motor", "HealthResponse",
            auth?: false
          )
      },
      "/api/v1/health" => %{
        "get" =>
          json_op("observability", "getHealthV1", "Alias versionado de health", "HealthResponse",
            auth?: false
          )
      },
      "/ready" => %{
        "get" =>
          json_op(
            "observability",
            "getReady",
            "Readiness real do nó (processos do WALLY_ROLE vivos e tabelas DETS saudáveis; 200 ou 503)",
            "ReadyResponse",
            auth?: false
          )
          |> put_in(
            ["responses", "503"],
            error_ref("Nó não pronto (DETS ou supervisor degradado)")
          )
      },
      "/api/v1/ready" => %{
        "get" =>
          json_op(
            "observability",
            "getReadyV1",
            "Alias versionado de readiness (200 ou 503)",
            "ReadyResponse",
            auth?: false
          )
          |> put_in(
            ["responses", "503"],
            error_ref("Nó não pronto (DETS ou supervisor degradado)")
          )
      },
      "/schema/wally.schema.json" => %{
        "get" =>
          json_op(
            "pipelines",
            "getWallyJsonSchema",
            "JSON Schema Draft 2020-12 público para validação e autocomplete de .wally.json",
            nil,
            auth?: false
          )
      },
      "/api/v1/schema/wally.schema.json" => %{
        "get" =>
          json_op(
            "pipelines",
            "getWallyJsonSchemaV1",
            "Alias versionado do JSON Schema Draft 2020-12 de .wally.json",
            nil,
            auth?: false
          )
      },
      "/api/v1/pipelines/lint" => %{
        "post" =>
          json_write_op(
            "pipelines",
            "lintPipeline",
            "Valida definição de pipeline em JSON ou JSONC sem persistir e devolve definition_hash",
            nil
          )
      },
      "/api/v1/pipelines/format" => %{
        "post" =>
          json_write_op(
            "pipelines",
            "formatPipeline",
            "Valida e formata definição .wally.json (JSON ou JSONC) em JSON canônico limpo (style=jobs|steps)",
            nil
          )
      },
      "/api/v1/system/backup" => %{
        "post" =>
          json_write_op(
            "system",
            "createSystemBackup",
            "Gera hot-backup atômico (.tgz 0600) dos 3 DETS + audit.jsonl + templates.json + manifest.json (?download=true faz stream binário com x-wally-sha256)",
            nil,
            params: [query_param("download", "Quando true, transmite o arquivo .tgz diretamente")]
          )
      },
      "/api/v1/system/vault/rekey" => %{
        "post" =>
          json_write_op(
            "vault",
            "rekeyVault",
            "Recriptografa atomicamente todos os registros AEAD do cofre com a nova WALLY_MASTER_KEY usando WALLY_MASTER_KEY_PREVIOUS como fallback",
            nil
          )
      },
      "/api/v1/integrations/github/repos" => %{
        "get" =>
          json_op(
            "gitops",
            "listGithubRepos",
            "Lista repositórios acessíveis no GitHub / GitHub Enterprise para onboarding GitOps",
            nil,
            params: [
              query_param("page", "Página (padrão 1)"),
              query_param("per_page", "Itens por página (padrão 20, teto 50)"),
              query_param("search", "Filtro textual por full_name")
            ]
          )
      },
      "/api/v1/integrations/github/file" => %{
        "get" =>
          json_op(
            "gitops",
            "readGithubWallyFile",
            "Lê e valida .wally.json (JSON ou JSONC, inclusive paths de monorepo) no GitHub por ref/SHA",
            nil,
            params: [
              query_param("repo", "Repositório owner/name"),
              query_param(
                "path",
                "Caminho permitido (.wally.json, .wally/*.json, **/.wally.json, **/*.wally.json)"
              ),
              query_param("ref", "Branch, tag ou commit SHA (padrão main)")
            ]
          )
      },
      "/metrics" => %{
        "get" => %{
          "tags" => ["observability"],
          "operationId" => "getPrometheusMetrics",
          "summary" =>
            "Exposição Prometheus text/plain 0.0.4 (protegível via WALLY_METRICS_TOKEN)",
          "responses" => %{
            "200" => %{
              "description" => "Métricas Prometheus",
              "content" => %{"text/plain" => %{"schema" => %{"type" => "string"}}}
            },
            "401" => error_ref("Não autorizado")
          }
        }
      },
      "/api/v1/openapi.json" => %{
        "get" => json_op("discovery", "getOpenApiSpec", "Especificação OpenAPI 3.1.0", nil)
      },
      "/api/v1/events" => %{
        "get" => %{
          "tags" => ["streaming"],
          "operationId" => "streamEvents",
          "summary" => "Stream SSE em tempo real de jobs, logs, runs e pipelines",
          "parameters" => [
            %{
              "name" => "max_events",
              "in" => "query",
              "required" => false,
              "schema" => %{"type" => "integer", "minimum" => 0}
            }
          ],
          "responses" => %{
            "200" => %{
              "description" => "Fluxo text/event-stream",
              "content" => %{"text/event-stream" => %{"schema" => %{"type" => "string"}}}
            },
            "401" => error_ref("Não autorizado")
          }
        }
      },
      "/api/v1/pipelines" => %{
        "get" =>
          json_op(
            "pipelines",
            "listPipelines",
            "Lista pipelines persistidas. Com acl.read, some da lista quem não é admin nem tem papel da lista.",
            nil
          ),
        "post" =>
          json_write_op("pipelines", "createPipeline", "Cria nova pipeline DAG", "PipelineInput",
            status: "201"
          )
      },
      "/api/v1/pipelines/{id}/refs" => %{
        "get" =>
          json_op(
            "pipelines",
            "listPipelineRefs",
            "Lista branches do repositório SCM da pipeline via git ls-remote autenticado",
            nil,
            params: [id_param()]
          )
      },
      "/api/v1/pipelines/{id}/bind" => %{
        "post" => %{
          "tags" => ["pipelines"],
          "operationId" => "bindPipeline",
          "summary" =>
            "Liga origin studio|git e o par provider/repo. origin=git exige provider+repo; o par é único entre pipelines.",
          "parameters" => [id_param()],
          "requestBody" => %{
            "required" => true,
            "content" => %{
              "application/json" => %{
                "schema" => %{"$ref" => "#/components/schemas/PipelineBindInput"}
              }
            }
          },
          "responses" => %{
            "200" => json_resp("Pipeline ligada", "Pipeline"),
            "401" => error_ref("Não autorizado"),
            "403" => error_ref("Proibido"),
            "404" => error_ref("Pipeline inexistente"),
            "409" => error_ref("BIND_CONFLICT: provider+repo já ligados a outra pipeline"),
            "422" => error_ref("INVALID_ORIGIN ou INVALID_BIND")
          }
        }
      },
      "/api/v1/pipelines/{id}/sync" => %{
        "post" => %{
          "tags" => ["pipelines"],
          "operationId" => "syncGitopsPipeline",
          "summary" =>
            "Sincroniza sob demanda a DAG .wally.json remota de uma pipeline origin=git vinculada a GitHub ou GitLab sem exigir git push.",
          "parameters" => [id_param()],
          "requestBody" => %{
            "required" => false,
            "content" => %{
              "application/json" => %{
                "schema" => %{"$ref" => "#/components/schemas/PipelineSyncInput"}
              }
            }
          },
          "responses" => %{
            "200" => json_resp("DAG GitOps sincronizada", "Pipeline"),
            "401" => error_ref("Não autorizado"),
            "403" => error_ref("Proibido"),
            "404" => error_ref("Pipeline inexistente"),
            "409" => error_ref("CONNECTOR_NOT_CONFIGURED"),
            "422" =>
              error_ref(
                "INVALID_BIND, INVALID_REVISION, PIPELINE_FILE_MISSING, PIPELINE_FILE_INVALID ou PIPELINE_FILE_TOO_LARGE"
              ),
            "502" =>
              error_ref("TOKEN_SCOPE_INSUFFICIENT, GITHUB_UNREACHABLE ou GITLAB_UNREACHABLE")
          }
        }
      },
      "/api/v1/pipelines/{id}" => %{
        "get" =>
          json_op(
            "pipelines",
            "getPipeline",
            "Obtém pipeline por ID. Sem papel de acl.read devolve 404, não 403.",
            "Pipeline",
            params: [id_param()]
          ),
        "put" => %{
          "tags" => ["pipelines"],
          "operationId" => "updatePipeline",
          "summary" =>
            "Substitui name/steps/branches/every_seconds/schedule e, se enviado, concurrency, on, parameters e acl. Omitir parameters ou acl preserva o valor atual. Mudar acl gera evento de auditoria. origin=git devolve 409 GITOPS_READONLY.",
          "parameters" => [id_param()],
          "requestBody" => %{
            "required" => false,
            "content" => %{
              "application/json" => %{
                "schema" => %{"$ref" => "#/components/schemas/PipelineInput"}
              }
            }
          },
          "responses" => %{
            "200" => json_resp("OK", "Pipeline"),
            "401" => error_ref("Não autorizado"),
            "403" => error_ref("Proibido"),
            "404" => error_ref("Pipeline inexistente"),
            "409" => error_ref("GITOPS_READONLY quando origin=git"),
            "422" => error_ref("Entidade inválida")
          }
        },
        "delete" =>
          json_op(
            "pipelines",
            "deletePipeline",
            "Remove pipeline e runs terminais em cascata",
            nil,
            params: [id_param()]
          )
      },
      "/api/v1/pipelines/{id}/triggers" => %{
        "post" =>
          json_write_op(
            "runs",
            "triggerPipeline",
            "Dispara run manual com revision, env livre e parameters tipados, ou agenda. Com acl.operate, exige admin ou papel de operate; senão 403. Sem acl.read a pipeline some e o disparo devolve 404.",
            "TriggerInput",
            status: "201",
            params: [id_param()]
          )
      },
      "/api/v1/runs" => %{
        "get" =>
          json_op(
            "runs",
            "listRuns",
            "Lista runs derivadas, status agregado, resumo JUnit em tests e upstream_trigger_id/upstream_pipeline_id quando a run nasceu de on.pipeline",
            nil
          )
      },
      "/api/v1/runs/archive" => %{
        "get" =>
          json_op(
            "runs",
            "listArchivedRuns",
            "Lista resumos frios (.jsonl.gz) de runs podadas pela retenção com filtro estrito de ACL por pipeline (?pipeline_id=&limit=)",
            nil
          )
      },
      "/api/v1/runs/{id}" => %{
        "get" =>
          json_op(
            "runs",
            "getRun",
            "Obtém a run com tests {total, failed, errors, skipped} e failed_cases (nome + mensagem)",
            nil,
            params: [id_param()]
          )
      },
      "/api/v1/runs/{id}/cancel" => %{
        "post" =>
          json_write_op(
            "runs",
            "cancelRun",
            "Cancela a run inteira: jobs queued, running e waiting_approval",
            nil,
            params: [id_param()]
          )
      },
      "/api/v1/jobs" => %{
        "get" =>
          json_op("jobs", "listJobs", "Lista jobs (suporta ?include_log=false)", nil,
            params: [
              %{
                "name" => "include_log",
                "in" => "query",
                "required" => false,
                "schema" => %{"type" => "string", "enum" => ["true", "false"]}
              }
            ]
          )
      },
      "/api/v1/jobs/{id}" => %{
        "get" => json_op("jobs", "getJob", "Obtém job enriquecido", nil, params: [id_param()])
      },
      "/api/v1/jobs/{id}/log" => %{
        "get" =>
          json_op("jobs", "getJobLogSlice", "Lê fatia incremental UTF-8 do log por offset", nil,
            params: [
              id_param(),
              %{
                "name" => "offset",
                "in" => "query",
                "required" => false,
                "schema" => %{"type" => "integer", "minimum" => 0}
              }
            ]
          )
      },
      "/api/v1/jobs/{id}/artifacts" => %{
        "get" =>
          json_op(
            "artifacts",
            "listJobArtifacts",
            "Lista artefatos regulares arquivados com SHA-256",
            nil,
            params: [id_param()]
          )
      },
      "/api/v1/jobs/{id}/artifacts/{filename}" => %{
        "get" => %{
          "tags" => ["artifacts"],
          "operationId" => "downloadJobArtifact",
          "summary" => "Transmite artefato binário em chunks de 64 KiB e devolve X-Wally-Sha256",
          "parameters" => [id_param(), path_param("filename")],
          "responses" => %{
            "200" => %{
              "description" => "Download binário",
              "content" => %{
                "application/octet-stream" => %{
                  "schema" => %{"type" => "string", "format" => "binary"}
                }
              }
            },
            "404" => error_ref("Não encontrado"),
            "422" => error_ref("Nome de artefato inválido")
          }
        }
      },
      "/api/v1/jobs/{id}/cancel" => %{
        "post" =>
          json_write_op(
            "jobs",
            "cancelJob",
            "Cancela job queued/running/waiting_approval e grupo PGID",
            nil,
            params: [id_param()]
          )
      },
      "/api/v1/jobs/{id}/approve" => %{
        "post" =>
          json_write_op(
            "jobs",
            "approveJobGate",
            "Aprova gate manual com trilha de auditoria. Objeto approval pode exigir papel Salus e recusar o autor do disparo (403). Prazo vencido responde 409 NOT_APPROVABLE depois de GATE_EXPIRED.",
            nil,
            params: [id_param()]
          )
      },
      "/api/v1/jobs/{id}/reject" => %{
        "post" =>
          json_write_op(
            "jobs",
            "rejectJobGate",
            "Rejeita gate manual com trilha de auditoria (GATE_REJECTED). As mesmas regras de papel, autor e prazo do approve valem aqui. Prazo vencido grava GATE_EXPIRED e libera steps if: failure.",
            nil,
            params: [id_param()]
          )
      },
      "/api/v1/jobs/{id}/retry" => %{
        "post" =>
          json_write_op("jobs", "retryJob", "Reexecuta job falho ou cancelado", nil,
            params: [id_param()]
          )
      },
      "/api/v1/integrations/gitlab/projects" => %{
        "get" =>
          json_op(
            "vault",
            "listGitlabProjects",
            "Lista repositórios GitLab visíveis ao token do conector (membership, paginado)",
            nil
          )
      },
      "/api/v1/integrations/gitlab/blob" => %{
        "get" =>
          json_op(
            "vault",
            "readGitlabWallyBlob",
            "Lê .wally.json na ref pedida via Files API; path allowlist estrita",
            nil
          )
      },
      "/api/v1/integrations" => %{
        "get" =>
          json_op(
            "vault",
            "listIntegrations",
            "Lista metadados write-only dos 4 provedores SCM",
            nil
          )
      },
      "/api/v1/integrations/iam" => %{
        "get" =>
          json_op(
            "vault",
            "getIamIntegration",
            "Obtém configuração mascarada write-only do provedor IAM plugável (Salus, GenericOidc ou LocalBearer) e capabilities ativas",
            "IamIntegrationConfig"
          ),
        "put" =>
          json_write_op(
            "vault",
            "putIamIntegration",
            "Persiste provedor IAM plugável no Cofre AES-256-GCM com rekey_guard ao trocar issuer_url e pre-flight de sondas antes de required=true",
            "IamIntegrationInput"
          ),
        "delete" =>
          json_op(
            "vault",
            "deleteIamIntegration",
            "Remove override IAM do Cofre e restaura precedência ENV / LocalBearer",
            "IamIntegrationConfig"
          )
      },
      "/api/v1/integrations/iam/test" => %{
        "post" =>
          json_write_op(
            "vault",
            "testIamIntegration",
            "Executa sondas pre-flight do provedor IAM (OIDC Discovery, JWKS, Salus) sem persistir no Cofre",
            "IamIntegrationInput"
          )
      },
      "/api/v1/system/ui" => %{
        "get" =>
          json_op(
            "system",
            "getSystemUiConfig",
            "Inspeciona estado runtime da Console Web (frontend_enabled, locked_by_env, source e prontidão S2S anti-lockout)",
            "SystemUiConfig"
          ),
        "put" => %{
          "tags" => ["system"],
          "operationId" => "putSystemUiConfig",
          "summary" =>
            "Ativa ou desativa a Console Web em runtime. Recusa com 409 FRONTEND_MODE_LOCKED_BY_ENV quando WALLY_FRONTEND_LOCKED=true e com 409 UI_DISABLE_LOCKOUT_RISK sem credencial S2S ativa.",
          "requestBody" => %{
            "required" => true,
            "content" => %{
              "application/json" => %{
                "schema" => %{"$ref" => "#/components/schemas/SystemUiInput"}
              }
            }
          },
          "responses" => %{
            "200" => json_resp("Estado da Console Web atualizado", "SystemUiConfig"),
            "401" => error_ref("Não autorizado"),
            "403" => error_ref("Proibido"),
            "409" => error_ref("FRONTEND_MODE_LOCKED_BY_ENV ou UI_DISABLE_LOCKOUT_RISK"),
            "422" => error_ref("Payload inválido")
          }
        }
      },
      "/api/v1/system/storage" => %{
        "get" =>
          json_op(
            "system",
            "getSystemStorageConfig",
            "Inspeciona métricas do banco DETS, contadores monotônicos, offload .log.gz, arquivo frio e recomendações do Scale Advisor",
            "SystemStorageConfig"
          ),
        "put" => %{
          "tags" => ["system"],
          "operationId" => "putSystemStorageConfig",
          "summary" =>
            "Ativa ou desativa Tiered Storage em runtime, configura retenção justa padrão por pipeline e opcionalmente compacta logs existentes. Recusa com 409 STORAGE_MODE_LOCKED_BY_ENV quando WALLY_TIERED_STORAGE_LOCKED=true.",
          "requestBody" => %{
            "required" => true,
            "content" => %{
              "application/json" => %{
                "schema" => %{"$ref" => "#/components/schemas/SystemStorageInput"}
              }
            }
          },
          "responses" => %{
            "200" =>
              json_resp("Configuração de Tiered Storage atualizada", "SystemStorageConfig"),
            "401" => error_ref("Não autorizado"),
            "403" => error_ref("Proibido"),
            "409" => error_ref("STORAGE_MODE_LOCKED_BY_ENV"),
            "422" => error_ref("Payload inválido ou INVALID_KEEP_RUNS")
          }
        }
      },
      "/api/v1/system/storage/compact" => %{
        "post" =>
          json_op(
            "system",
            "compactSystemStorage",
            "Compacta retroativamente logs inline de jobs terminais em arquivos .log.gz (0600) e libera memória/DETS sem reiniciar",
            "SystemStorageCompactResponse"
          )
      },
      "/api/v1/runners" => %{
        "get" =>
          json_op(
            "runners",
            "listRunners",
            "Lista frota de runners (embedded e remotos), status online/draining/offline, tags runs_on, slots e heartbeat",
            nil
          ),
        "post" =>
          json_write_op(
            "runners",
            "registerRunner",
            "Registra runner remoto e emite token Bearer wally_rnr_* uma única vez (persistido apenas como SHA-256)",
            "RunnerRegisterInput",
            status: "201"
          )
      },
      "/api/v1/runners/{id}" => %{
        "get" =>
          json_op(
            "runners",
            "getRunner",
            "Obtém metadados e ocupação de slots do runner",
            "Runner",
            params: [id_param()]
          ),
        "patch" =>
          json_write_op(
            "runners",
            "updateRunner",
            "Atualiza tags runs_on, nome ou estado administrativo (active | draining) do runner",
            "RunnerUpdateInput",
            params: [id_param()]
          ),
        "delete" => %{
          "tags" => ["runners"],
          "operationId" => "deleteRunner",
          "summary" =>
            "Revoga token e remove runner remoto (409 RUNNER_BUSY se houver leases em execução)",
          "parameters" => [id_param()],
          "responses" => %{
            "200" => json_resp("Runner removido"),
            "401" => error_ref("Não autorizado"),
            "403" => error_ref("Proibido"),
            "404" => error_ref("RUNNER_NOT_FOUND"),
            "409" => error_ref("RUNNER_BUSY")
          }
        }
      },
      "/api/v1/runners/enroll" => %{
        "post" => %{
          "tags" => ["runners"],
          "operationId" => "enrollRunner",
          "summary" =>
            "Auto-enrollment de runner remoto efêmero/Kubernetes autenticado exclusivamente por WALLY_RUNNER_BOOTSTRAP_TOKEN",
          "security" => [%{"RunnerBootstrapAuth" => []}],
          "requestBody" => %{
            "required" => false,
            "content" => %{
              "application/json" => %{
                "schema" => %{"$ref" => "#/components/schemas/RunnerEnrollInput"}
              }
            }
          },
          "responses" => %{
            "201" => json_resp("Runner inscrito e token wally_rnr_* emitido"),
            "401" => error_ref("RUNNER_BOOTSTRAP_UNAUTHORIZED"),
            "403" => error_ref("RUNNER_BOOTSTRAP_DISABLED"),
            "422" => error_ref("Payload inválido")
          }
        }
      },
      "/api/v1/runners/deregister" => %{
        "post" => %{
          "tags" => ["runners"],
          "operationId" => "deregisterRunner",
          "summary" =>
            "Auto-remoção graciosa (SIGTERM) do próprio runner autenticado via Bearer wally_rnr_* quando livre de leases",
          "security" => [%{"RunnerBearerAuth" => []}],
          "responses" => %{
            "200" => json_resp("Runner desregistrado"),
            "401" => error_ref("RUNNER_UNAUTHORIZED"),
            "404" => error_ref("RUNNER_NOT_FOUND"),
            "409" => error_ref("RUNNER_BUSY")
          }
        }
      },
      "/api/v1/runners/heartbeat" => %{
        "post" => %{
          "tags" => ["runners"],
          "operationId" => "runnerHeartbeat",
          "summary" =>
            "Renova presença TTL do runner autenticado via Bearer wally_rnr_* e devolve cancel_leases pendentes",
          "security" => [%{"RunnerBearerAuth" => []}],
          "requestBody" => %{
            "required" => false,
            "content" => %{
              "application/json" => %{
                "schema" => %{"$ref" => "#/components/schemas/RunnerHeartbeatInput"}
              }
            }
          },
          "responses" => %{
            "200" => json_resp("Heartbeat registrado"),
            "401" => error_ref("RUNNER_UNAUTHORIZED"),
            "422" => error_ref("Payload inválido")
          }
        }
      },
      "/api/v1/runners/claim" => %{
        "post" => %{
          "tags" => ["runners"],
          "operationId" => "claimRunnerJob",
          "summary" =>
            "Long-poll HTTP Pull para reivindicar step compatível com as tags do runner; devolve 200 JobExecutionBundle com lease_epoch ou 204 quando vazio",
          "security" => [%{"RunnerBearerAuth" => []}],
          "requestBody" => %{
            "required" => false,
            "content" => %{
              "application/json" => %{
                "schema" => %{"$ref" => "#/components/schemas/RunnerClaimInput"}
              }
            }
          },
          "responses" => %{
            "200" => json_resp("Lease concedido", "JobExecutionBundle"),
            "204" => %{"description" => "Nenhum step elegível disponível no intervalo"},
            "401" => error_ref("RUNNER_UNAUTHORIZED"),
            "422" => error_ref("Payload inválido")
          }
        }
      },
      "/api/v1/runners/leases/{lease_id}/log" => %{
        "post" => %{
          "tags" => ["runners"],
          "operationId" => "appendRunnerLeaseLog",
          "summary" =>
            "Anexa chunk UTF-8 ao log do job validando fencing token lease_epoch (409 STALE_LEASE se vencido)",
          "security" => [%{"RunnerBearerAuth" => []}],
          "parameters" => [path_param("lease_id")],
          "requestBody" => %{
            "required" => true,
            "content" => %{
              "application/json" => %{
                "schema" => %{"$ref" => "#/components/schemas/RunnerLeaseLogInput"}
              }
            }
          },
          "responses" => %{
            "200" => json_resp("Chunk anexado"),
            "401" => error_ref("RUNNER_UNAUTHORIZED"),
            "404" => error_ref("LEASE_NOT_FOUND"),
            "409" => error_ref("STALE_LEASE"),
            "422" => error_ref("Payload inválido")
          }
        }
      },
      "/api/v1/runners/leases/{lease_id}/artifacts/{filename}" => %{
        "put" => %{
          "tags" => ["runners"],
          "operationId" => "uploadRunnerLeaseArtifact",
          "summary" =>
            "Upload binário em streaming (chunks de 64 KiB) de artefato do lease ativo validando x-wally-lease-epoch e x-wally-sha256",
          "security" => [%{"RunnerBearerAuth" => []}],
          "parameters" => [
            path_param("lease_id"),
            path_param("filename"),
            %{
              "name" => "x-wally-lease-epoch",
              "in" => "header",
              "required" => true,
              "schema" => %{"type" => "integer", "minimum" => 1}
            },
            %{
              "name" => "x-wally-sha256",
              "in" => "header",
              "required" => true,
              "schema" => %{"type" => "string"}
            }
          ],
          "requestBody" => %{
            "required" => true,
            "content" => %{
              "application/octet-stream" => %{
                "schema" => %{"type" => "string", "format" => "binary"}
              }
            }
          },
          "responses" => %{
            "200" => json_resp("Artefato arquivado com SHA-256 verificado"),
            "401" => error_ref("RUNNER_UNAUTHORIZED"),
            "404" => error_ref("LEASE_NOT_FOUND"),
            "409" => error_ref("STALE_LEASE"),
            "413" => error_ref("ARTIFACT_TOO_LARGE"),
            "422" => error_ref("INVALID_ARTIFACT_NAME ou ARTIFACT_SHA256_MISMATCH")
          }
        }
      },
      "/api/v1/runners/leases/{lease_id}/upstream-artifacts/{step_key}/{filename}" => %{
        "get" => %{
          "tags" => ["runners"],
          "operationId" => "downloadRunnerUpstreamArtifact",
          "summary" =>
            "Download binário em streaming (64 KiB chunks) de artefato upstream requerido pelo workspace do lease ativo",
          "security" => [%{"RunnerBearerAuth" => []}],
          "parameters" => [
            path_param("lease_id"),
            path_param("step_key"),
            path_param("filename")
          ],
          "responses" => %{
            "200" => %{
              "description" => "Stream binário com X-Wally-Sha256",
              "content" => %{
                "application/octet-stream" => %{
                  "schema" => %{"type" => "string", "format" => "binary"}
                }
              }
            },
            "401" => error_ref("RUNNER_UNAUTHORIZED"),
            "404" => error_ref("LEASE_NOT_FOUND ou NOT_FOUND"),
            "409" => error_ref("STALE_LEASE")
          }
        }
      },
      "/api/v1/runners/leases/{lease_id}/finish" => %{
        "post" => %{
          "tags" => ["runners"],
          "operationId" => "finishRunnerLease",
          "summary" =>
            "Encerra lease reportando status terminal, exit_code e resumo JUnit validando lease_epoch",
          "security" => [%{"RunnerBearerAuth" => []}],
          "parameters" => [path_param("lease_id")],
          "requestBody" => %{
            "required" => true,
            "content" => %{
              "application/json" => %{
                "schema" => %{"$ref" => "#/components/schemas/RunnerLeaseFinishInput"}
              }
            }
          },
          "responses" => %{
            "200" => json_resp("Lease finalizado"),
            "401" => error_ref("RUNNER_UNAUTHORIZED"),
            "404" => error_ref("LEASE_NOT_FOUND"),
            "409" => error_ref("STALE_LEASE"),
            "422" => error_ref("Payload inválido")
          }
        }
      },
      "/api/v1/integrations/{provider}" => %{
        "put" =>
          json_write_op(
            "vault",
            "putIntegration",
            "Configura URL/token/segredo de webhook SCM cifrados",
            nil,
            params: [path_param("provider")]
          ),
        "delete" =>
          json_op(
            "vault",
            "deleteIntegration",
            "Remove override cifrado do conector SCM",
            nil,
            params: [path_param("provider")]
          )
      },
      "/api/v1/integrations/{provider}/test" => %{
        "post" =>
          json_write_op(
            "vault",
            "testIntegration",
            "Valida conectividade SCM via git ls-remote",
            nil,
            params: [path_param("provider")]
          )
      },
      "/api/v1/secrets" => %{
        "get" =>
          json_op(
            "vault",
            "listSecrets",
            "Lista metadados de segredos de step, inclusive type env|file|ssh_key",
            nil
          ),
        "post" =>
          json_write_op(
            "vault",
            "createSecret",
            "Grava segredo cifrado. type=env (padrao) injeta o valor no env; type=file|ssh_key materializa arquivo 0600 e exporta WALLY_SECRET_FILE_<NOME>. Nome SSH_* so e aceito com file ou ssh_key.",
            nil
          )
      },
      "/api/v1/secrets/{name}" => %{
        "put" =>
          json_write_op(
            "vault",
            "putSecret",
            "Atualiza segredo cifrado. type omitido preserva o tipo gravado.",
            nil,
            params: [path_param("name")]
          ),
        "delete" =>
          json_op("vault", "deleteSecret", "Remove segredo cifrado", nil,
            params: [path_param("name")]
          )
      },
      "/api/v1/notifications" => %{
        "get" =>
          json_op(
            "notifications",
            "getNotificationsConfig",
            "Obtém metadados mascarados de notificação outbound",
            "NotificationConfig"
          ),
        "put" =>
          json_write_op(
            "notifications",
            "putNotificationsConfig",
            "Salva/atualiza canal outbound cifrado (webhook, discord, slack)",
            nil
          ),
        "delete" =>
          json_op(
            "notifications",
            "deleteNotificationsConfig",
            "Remove configuração de notificação outbound",
            "NotificationConfig"
          )
      },
      "/api/v1/notifications/test" => %{
        "post" =>
          json_write_op(
            "notifications",
            "testNotificationDelivery",
            "Dispara evento síncrono notification.test para validação fim a fim",
            nil
          )
      },
      "/api/v1/webhooks/{provider}" => %{
        "post" => %{
          "tags" => ["webhooks"],
          "operationId" => "ingestProviderWebhook",
          "summary" =>
            "Recebe webhook assinado de GitHub, GitLab, Azure DevOps ou Bitbucket (Push, Merge Request/Pull Request e Tag). Com ?pipeline_id= dispara aquela pipeline; sem ?pipeline_id= roteia automaticamente pelo repositório do payload para todas as pipelines vinculadas. Sem on, MR e tag são ignorados. Webhook não é usuário: ACL da pipeline não exige papel.",
          "security" => [],
          "parameters" => [
            path_param("provider"),
            %{
              "name" => "pipeline_id",
              "in" => "query",
              "required" => false,
              "schema" => %{"type" => "string"}
            }
          ],
          "responses" => %{
            "201" => json_resp("Trigger criado"),
            "202" => json_resp("Ignorado por filtro de branch, evento ou MR/tag fechado"),
            "401" => error_ref("Assinatura de webhook ausente ou inválida"),
            "422" =>
              error_ref(
                "PIPELINE_REPO_MISMATCH, PIPELINE_FILE_MISSING, PIPELINE_FILE_INVALID ou PIPELINE_FILE_TOO_LARGE"
              )
          }
        }
      },
      "/api/v1/auth/status" => %{
        "get" =>
          json_op("auth", "getAuthStatus", "Status público da federação Salus IAM", nil,
            auth?: false
          )
      },
      "/api/v1/auth/session" => %{
        "get" =>
          json_op("auth", "getAuthSession", "Inspeciona sessão/identidade atual", nil,
            auth?: false
          )
      },
      "/api/v1/auth/login" => %{
        "post" =>
          json_write_op("auth", "loginSalusSession", "Autentica sessão Phantom Cookie", nil)
      },
      "/api/v1/auth/logout" => %{
        "post" =>
          json_write_op("auth", "logoutSalusSession", "Encerra sessão Phantom Cookie", nil)
      },
      "/api/v1/auth/connectivity" => %{
        "get" =>
          json_op("auth", "checkSalusConnectivity", "Executa sondas de conectividade Salus", nil,
            auth?: false
          )
      },
      "/api/v1/auth/users" => %{
        "get" => json_op("auth", "listSalusUsers", "Lista usuários Salus IAM (iam:admin)", nil),
        "post" =>
          json_write_op("auth", "createSalusUser", "Cria usuário Salus IAM (iam:admin)", nil,
            status: "201"
          )
      },
      "/api/v1/auth/users/{id}" => %{
        "patch" =>
          json_write_op("auth", "updateSalusUser", "Atualiza usuário Salus IAM", nil,
            params: [id_param()]
          ),
        "delete" =>
          json_op("auth", "deleteSalusUser", "Remove usuário Salus IAM", nil,
            params: [id_param()]
          )
      },
      "/api/v1/auth/token" => %{
        "post" =>
          json_write_op(
            "auth",
            "issueSalusToken",
            "Emite token S2S client_credentials / token-exchange",
            nil
          )
      },
      "/api/v1/auth/token/introspect" => %{
        "post" => json_write_op("auth", "introspectSalusToken", "Introspeciona token Salus", nil)
      },
      "/api/v1/auth/token/revoke" => %{
        "post" => json_write_op("auth", "revokeSalusToken", "Revoga token Salus", nil)
      },
      "/api/v1/templates" => %{
        "get" =>
          json_op(
            "templates",
            "listStepTemplates",
            "Lista templates publicados com nome e versões",
            nil
          ),
        "post" =>
          json_write_op(
            "templates",
            "publishStepTemplate",
            "Publica uma versão imutável de template. Republicar a mesma versão responde 409.",
            "StepTemplateInput",
            status: "201"
          )
      },
      "/api/v1/templates/{name}/{version}" => %{
        "get" =>
          json_op(
            "templates",
            "getStepTemplate",
            "Devolve o corpo da versão publicada",
            "StepTemplate",
            params: [
              %{
                "name" => "name",
                "in" => "path",
                "required" => true,
                "schema" => %{"type" => "string"}
              },
              %{
                "name" => "version",
                "in" => "path",
                "required" => true,
                "schema" => %{"type" => "integer", "minimum" => 1}
              }
            ]
          )
      },
      "/api/v1/plugins" => %{
        "get" =>
          json_op(
            "plugins",
            "listStepPlugins",
            "Lista Step Plugins tipados (built-in curados e customizados publicados)",
            nil,
            params: [
              query_param(
                "category",
                "Filtro opcional por categoria (ex.: secops, containers, cloud-aws, cloud-azure, ci-lang)"
              ),
              query_param("source", "Filtro de origem: all (padrão), builtin ou custom")
            ]
          ),
        "post" =>
          json_write_op(
            "plugins",
            "publishStepPlugin",
            "Publica uma versão imutável de Step Plugin customizado (proibido '${{' em commands). Colisão responde 409.",
            "StepPluginInput",
            status: "201"
          )
          |> put_in(["responses", "409"], error_ref("PLUGIN_VERSION_EXISTS"))
      },
      "/api/v1/plugins/{name}/{version}" => %{
        "get" =>
          json_op(
            "plugins",
            "getStepPlugin",
            "Devolve o manifesto tipado e steps da versão do Step Plugin",
            "StepPlugin",
            params: [
              %{
                "name" => "name",
                "in" => "path",
                "required" => true,
                "schema" => %{"type" => "string"}
              },
              %{
                "name" => "version",
                "in" => "path",
                "required" => true,
                "schema" => %{"type" => "integer", "minimum" => 1}
              }
            ]
          )
          |> put_in(["responses", "404"], error_ref("Plugin não encontrado"))
      },
      "/api/v1/marketplace" => %{
        "get" =>
          json_op(
            "marketplace",
            "listMarketplaceBlueprints",
            "Lista os blueprints oficiais bilíngues (pt-BR e en) do Marketplace de Pipelines",
            nil,
            params: [
              query_param("lang", "Idioma: pt-BR (padrão) ou en"),
              query_param("category", "Filtro opcional por categoria"),
              query_param("q", "Busca livre por slug, título, tags ou plugins")
            ]
          )
      },
      "/api/v1/marketplace/{slug}" => %{
        "get" =>
          json_op(
            "marketplace",
            "getMarketplaceBlueprint",
            "Obtém um blueprint oficial do Marketplace pronto para lint/save",
            "MarketplaceBlueprint",
            params: [
              path_param("slug"),
              query_param("lang", "Idioma: pt-BR (padrão) ou en")
            ]
          )
          |> put_in(["responses", "404"], error_ref("Blueprint não encontrado"))
      },
      "/api/v1/marketplace/{slug}/instantiate" => %{
        "post" =>
          json_write_op(
            "marketplace",
            "instantiateMarketplaceBlueprint",
            "Instancia um blueprint oficial do Marketplace criando uma nova pipeline auditada",
            "MarketplaceInstantiateInput",
            params: [path_param("slug")],
            status: "201"
          )
          |> put_in(["responses", "404"], error_ref("Blueprint não encontrado"))
      },
      "/api/v1/mcp/config" => %{
        "get" =>
          json_op(
            "mcp",
            "getMcpConfig",
            "Inspeciona o modo operacional ativo do servidor MCP (full, author_only, read_only), trava WALLY_MCP_MODE_LOCKED e catálogo das 14 tools por anel",
            "McpConfig"
          ),
        "put" => %{
          "tags" => ["mcp"],
          "operationId" => "putMcpConfig",
          "summary" =>
            "Atualiza em runtime o modo operacional do servidor MCP (persistido em DETS e cacheado em :persistent_term). Recusa com 409 MCP_MODE_LOCKED_BY_ENV quando WALLY_MCP_MODE_LOCKED=true.",
          "requestBody" => %{
            "required" => true,
            "content" => %{
              "application/json" => %{
                "schema" => %{"$ref" => "#/components/schemas/McpConfigInput"}
              }
            }
          },
          "responses" => %{
            "200" => json_resp("Configuração MCP atualizada", "McpConfig"),
            "401" => error_ref("Não autorizado"),
            "403" => error_ref("Proibido"),
            "409" => error_ref("MCP_MODE_LOCKED_BY_ENV"),
            "422" => error_ref("INVALID_MCP_MODE")
          }
        }
      },
      "/api/v1/mcp" => %{
        "get" => %{
          "tags" => ["mcp"],
          "operationId" => "probeMcpTransport",
          "summary" =>
            "Retorna HTTP 405 (Allow: POST) descrevendo os metadados do servidor MCP Streamable HTTP stateless",
          "responses" => %{
            "405" => json_resp("Method Not Allowed — use POST /api/v1/mcp"),
            "401" => error_ref("Não autorizado"),
            "403" => error_ref("Proibido")
          }
        },
        "post" => %{
          "tags" => ["mcp"],
          "operationId" => "handleMcpJsonRpc",
          "summary" =>
            "Endpoint JSON-RPC 2.0 Streamable HTTP do servidor Model Context Protocol (protocolos 2025-03-26 e 2024-11-05)",
          "requestBody" => %{
            "required" => true,
            "content" => %{
              "application/json" => %{
                "schema" => %{
                  "oneOf" => [
                    %{"$ref" => "#/components/schemas/McpJsonRpcRequest"},
                    %{
                      "type" => "array",
                      "items" => %{"$ref" => "#/components/schemas/McpJsonRpcRequest"}
                    }
                  ]
                }
              }
            }
          },
          "responses" => %{
            "200" => json_resp("Resposta JSON-RPC 2.0 unitária ou batch", "McpJsonRpcResponse"),
            "202" => %{"description" => "Notificação JSON-RPC aceita sem corpo"},
            "401" => error_ref("Não autorizado"),
            "403" => error_ref("Proibido / Anti-CSRF")
          }
        }
      },
      "/api/v1/audit" => %{
        "get" =>
          json_op(
            "audit",
            "listAuditEvents",
            "Lista a trilha append-only de mudanças de pipeline, bind, segredo, integração, template, plugin e notificação. Sem filtro devolve os mais recentes primeiro. limit padrão 50, teto 200. Mesmo papel de leitura de pipelines.",
            nil,
            params: [
              query_param(
                "resource",
                "pipeline, run, job, template, plugin, extension, secret, integration, notification, iam, system_ui, system_storage, mcp ou runner"
              ),
              query_param("resource_id", "Identificador do recurso"),
              query_param("actor", "id, e-mail ou system"),
              query_param("limit", "Quantidade máxima, padrão 50, teto 200")
            ]
          )
      },
      "/api/v1/docs" => %{
        "get" => docs_op("listDocsCatalog", "Lista catálogo de documentação embarcada", [])
      },
      "/api/v1/docs/{slug}" => %{
        "get" =>
          docs_op("getDocArticle", "Obtém artigo Markdown embarcado por slug", [
            path_param("slug")
          ])
      },
      "/api/v1/plugin-packages" => %{
        "get" =>
          json_op(
            "plugins-sdk",
            "listPluginPackages",
            "Lista pacotes de plugins SDK instalados",
            nil
          ),
        "post" => %{
          "tags" => ["plugins-sdk"],
          "operationId" => "installPluginPackage",
          "summary" => "Instala ou atualiza pacote .tgz de plugin SDK (ADR-119)",
          "parameters" => [
            %{
              "name" => "X-Wally-Package-Sha256",
              "in" => "header",
              "required" => true,
              "schema" => %{"type" => "string", "pattern" => "^[0-9a-f]{64}$"}
            }
          ],
          "requestBody" => %{
            "required" => true,
            "content" => %{
              "application/gzip" => %{"schema" => %{"type" => "string", "format" => "binary"}}
            }
          },
          "responses" => %{
            "201" => json_resp("Instalado", "PluginSummary"),
            "400" => json_resp("Pacote inválido", "PluginError"),
            "401" => error_ref("Não autorizado"),
            "403" => json_resp("Proibido", "PluginError"),
            "409" => json_resp("Conflito de versão/estado", "PluginError"),
            "413" => json_resp("Pacote acima do limite", "PluginError"),
            "422" => json_resp("Manifesto ou digest inválido", "PluginError")
          }
        }
      },
      "/api/v1/plugin-packages/catalog" => %{
        "get" =>
          json_op(
            "plugins-sdk",
            "listBundledPluginCatalog",
            "Lista o catálogo nativo embarcado (priv/bundled-plugins/*.tgz) com status de instalação",
            nil
          )
      },
      "/api/v1/plugin-packages/catalog/{id}/install" => %{
        "post" =>
          json_write_op(
            "plugins-sdk",
            "installBundledPluginPackage",
            "Instala pacote nativo embarcado do catálogo mantendo state=disabled e pin_to_menu=false",
            nil,
            params: [id_param()]
          )
          |> put_in(["responses", "201"], json_resp("Instalado"))
          |> put_in(
            ["responses", "404"],
            json_resp("Plugin não encontrado no catálogo", "PluginError")
          )
      },
      "/api/v1/plugin-packages/{id}" => %{
        "get" =>
          json_op(
            "plugins-sdk",
            "getPluginPackage",
            "Detalhe e saúde do plugin SDK",
            "PluginSummary",
            params: [id_param()]
          ),
        "delete" =>
          json_op(
            "plugins-sdk",
            "uninstallPluginPackage",
            "Desinstala plugin e revoga credenciais",
            nil,
            params: [id_param()]
          )
      },
      "/api/v1/plugin-packages/{id}/enable" => %{
        "post" =>
          json_write_op(
            "plugins-sdk",
            "enablePluginPackage",
            "Habilita plugin com grant e backend_ack",
            nil,
            params: [id_param()]
          )
      },
      "/api/v1/plugin-packages/{id}/disable" => %{
        "post" =>
          json_write_op(
            "plugins-sdk",
            "disablePluginPackage",
            "Desabilita plugin e purga delegações OBO",
            nil,
            params: [id_param()]
          )
      },
      "/api/v1/plugin-packages/{id}/credentials/rotate" => %{
        "post" =>
          json_write_op(
            "plugins-sdk",
            "rotatePluginCredentials",
            "Rotaciona api_key ou webhook_secret do plugin",
            nil,
            params: [id_param()]
          )
      },
      "/api/v1/plugin-packages/{id}/credentials/api_key" => %{
        "delete" =>
          json_op("plugins-sdk", "revokePluginApiKey", "Revoga API key sem desinstalar", nil,
            params: [id_param()]
          )
      },
      "/api/v1/plugin-packages/{id}/deliveries" => %{
        "get" =>
          json_op("plugins-sdk", "listPluginDeliveries", "Últimas 50 entregas de webhook", nil,
            params: [id_param()]
          )
      },
      "/api/v1/plugin-sts/rotate" => %{
        "post" =>
          json_write_op(
            "plugins-sdk",
            "rotatePluginSts",
            "Rotaciona chave Ed25519 do STS interno",
            nil
          )
      },
      "/api/v1/plugin-registry" => %{
        "get" =>
          json_op(
            "plugins-sdk",
            "getPluginRegistry",
            "Registro público de extensões dos plugins enabled",
            "PluginRegistry"
          )
      },
      "/api/v1/x/.well-known/jwks.json" => %{
        "get" =>
          json_op(
            "plugins-gateway",
            "getPluginJwks",
            "JWKS público Ed25519 do STS de plugins",
            "Jwks",
            auth?: false
          )
      },
      "/api/v1/x/{id}/{path}" => %{
        "get" => plugin_gateway_op("gatewayGet", "Proxy GET autenticado para backend do plugin"),
        "post" =>
          plugin_gateway_op("gatewayPost", "Proxy POST autenticado para backend do plugin"),
        "put" => plugin_gateway_op("gatewayPut", "Proxy PUT autenticado para backend do plugin"),
        "patch" =>
          plugin_gateway_op("gatewayPatch", "Proxy PATCH autenticado para backend do plugin"),
        "delete" =>
          plugin_gateway_op("gatewayDelete", "Proxy DELETE autenticado para backend do plugin")
      },
      "/plugin-assets/{id}/{sha}/{path}" => %{
        "get" =>
          json_op(
            "plugins-sdk",
            "getPluginAsset",
            "Serve asset estático de plugin enabled por mapa do manifesto",
            nil,
            auth?: false,
            params: [id_param(), path_param("sha"), path_param("path")]
          )
      },
      "/plugin-host/{id}/{sha}/shell.html" => %{
        "get" =>
          json_op(
            "plugins-sdk",
            "getPluginShell",
            "Serve shell HTML isolado do iframe sandbox",
            nil,
            auth?: false,
            params: [id_param(), path_param("sha")]
          )
      }
    }
  end

  defp plugin_gateway_op(op_id, summary) do
    %{
      "tags" => ["plugins-gateway"],
      "operationId" => op_id,
      "summary" => summary,
      "parameters" => [
        id_param(),
        path_param("path"),
        %{
          "name" => "X-Wally-Plugin-Id",
          "in" => "header",
          "required" => false,
          "schema" => %{"type" => "string"}
        },
        %{
          "name" => "X-Wally-Plugin-Token",
          "in" => "header",
          "required" => false,
          "description" => "Injetado pelo gateway no salto ao backend (JWT EdDSA 60s).",
          "schema" => %{"type" => "string"}
        },
        %{
          "name" => "X-Wally-On-Behalf-Of",
          "in" => "header",
          "required" => false,
          "description" => "JWT STS repassado pelo backend ao chamar a API do Wally em OBO.",
          "schema" => %{"type" => "string"}
        }
      ],
      "responses" => %{
        "200" => %{"description" => "Resposta sanitizada do backend do plugin"},
        "400" => json_resp("Requisição inválida", "PluginError"),
        "401" => error_ref("Não autorizado"),
        "403" => json_resp("Proibido", "PluginError"),
        "429" => json_resp("Rate limit", "PluginError"),
        "502" => json_resp("Erro no backend", "PluginError"),
        "503" => json_resp("Circuito aberto ou plugin desabilitado", "PluginError"),
        "504" => json_resp("Timeout no backend", "PluginError"),
        "508" => json_resp("Loop de gateway", "PluginError")
      }
    }
  end

  defp docs_op(op_id, summary, params) do
    language = %{"type" => "string", "enum" => ["pt-BR", "en"]}

    lang_param =
      query_param("lang", "Idioma da documentação. Apenas en seleciona inglês; padrão pt-BR.")
      |> Map.put("schema", Map.put(language, "default", "pt-BR"))

    json_op("docs", op_id, summary, nil, params: params ++ [lang_param])
    |> put_in(["responses", "200", "headers"], %{"Content-Language" => %{"schema" => language}})
    |> put_in(["responses", "404"], error_ref("Catálogo ou artigo indisponível nesse idioma"))
  end

  defp id_param, do: path_param("id")

  defp path_param(name) do
    %{
      "name" => name,
      "in" => "path",
      "required" => true,
      "schema" => %{"type" => "string"}
    }
  end

  defp query_param(name, description) do
    %{
      "name" => name,
      "in" => "query",
      "required" => false,
      "description" => description,
      "schema" => %{"type" => "string"}
    }
  end

  defp json_op(tag, op_id, summary, schema_name, opts \\ []) do
    params = Keyword.get(opts, :params, [])
    auth? = Keyword.get(opts, :auth?, true)

    base = %{
      "tags" => [tag],
      "operationId" => op_id,
      "summary" => summary,
      "responses" => %{
        "200" => json_resp("OK", schema_name),
        "401" => error_ref("Não autorizado"),
        "403" => error_ref("Proibido")
      }
    }

    base = if params != [], do: Map.put(base, "parameters", params), else: base
    if auth?, do: base, else: Map.put(base, "security", [])
  end

  defp json_write_op(tag, op_id, summary, req_schema_name, opts \\ []) do
    params = Keyword.get(opts, :params, [])
    status = Keyword.get(opts, :status, "200")

    req_schema =
      if is_binary(req_schema_name) do
        %{"$ref" => "#/components/schemas/#{req_schema_name}"}
      else
        %{"type" => "object"}
      end

    base = %{
      "tags" => [tag],
      "operationId" => op_id,
      "summary" => summary,
      "requestBody" => %{
        "required" => false,
        "content" => %{
          "application/json" => %{
            "schema" => req_schema
          }
        }
      },
      "responses" => %{
        status => json_resp("OK"),
        "401" => error_ref("Não autorizado"),
        "403" => error_ref("Proibido"),
        "422" => error_ref("Entidade inválida")
      }
    }

    if params != [], do: Map.put(base, "parameters", params), else: base
  end

  defp json_resp(desc, schema_name \\ nil) do
    schema =
      if is_binary(schema_name) do
        %{"$ref" => "#/components/schemas/#{schema_name}"}
      else
        %{"type" => "object"}
      end

    %{
      "description" => desc,
      "content" => %{
        "application/json" => %{
          "schema" => schema
        }
      }
    }
  end

  defp error_ref(desc) do
    %{
      "description" => desc,
      "content" => %{
        "application/json" => %{
          "schema" => %{"$ref" => "#/components/schemas/ErrorResponse"}
        }
      }
    }
  end
end
