defmodule WallyWest.Schema do
  @moduledoc """
  JSON Schema Draft 2020-12 público (`GET /schema/wally.schema.json` e
  `GET /api/v1/schema/wally.schema.json`) para validação e autocomplete de
  arquivos `.wally.json` (JSON ou JSONC) em IDEs e na CLI `wally`.
  """

  def pipeline_schema do
    %{
      "$schema" => "https://json-schema.org/draft/2020-12/schema",
      "$id" => "https://wally-west.local/schema/wally.schema.json",
      "title" => "Wally West Pipeline Definition (.wally.json)",
      "description" =>
        "Definição declarativa de pipeline DAG do Wally West (suporta JSON e JSONC com comentários // e /* */).",
      "type" => "object",
      "oneOf" => [
        %{"$ref" => "#/$defs/PipelineBody"},
        %{
          "type" => "object",
          "required" => ["pipeline"],
          "additionalProperties" => false,
          "properties" => %{
            "$schema" => %{"type" => "string"},
            "pipeline" => %{"$ref" => "#/$defs/PipelineBody"}
          }
        }
      ],
      "$defs" => %{
        "EnvMap" => %{
          "type" => ["object", "null"],
          "maxProperties" => 64,
          "description" =>
            "Mapa de variáveis de ambiente não secretas (pipeline.env < step.env < trigger.env/parameters < vault secrets).",
          "propertyNames" => %{
            "type" => "string",
            "pattern" => "^[A-Za-z_][A-Za-z0-9_]{0,63}$"
          },
          "additionalProperties" => %{
            "type" => "string",
            "maxLength" => 4096
          }
        },
        "RunsOnTags" => %{
          "type" => ["array", "null"],
          "maxItems" => 16,
          "uniqueItems" => true,
          "items" => %{
            "type" => "string",
            "maxLength" => 48,
            "pattern" =>
              "^(?:[a-z0-9][a-z0-9._:-]{0,31}|[a-z0-9._:-]*\\$\\{matrix\\.[A-Za-z_][A-Za-z0-9_]{0,47}\\}[a-z0-9._:-]*)$"
          }
        },
        "MatrixCellMap" => %{
          "type" => "object",
          "minProperties" => 1,
          "propertyNames" => %{
            "type" => "string",
            "pattern" => "^[A-Za-z_][A-Za-z0-9_]{0,47}$"
          },
          "additionalProperties" => %{
            "oneOf" => [
              %{"type" => ["string", "number", "boolean"]},
              %{
                "type" => "array",
                "minItems" => 1,
                "maxItems" => 16,
                "items" => %{"type" => "string"}
              }
            ]
          }
        },
        "StepStrategy" => %{
          "type" => ["object", "null"],
          "required" => ["matrix"],
          "additionalProperties" => false,
          "properties" => %{
            "matrix" => %{
              "type" => "object",
              "properties" => %{
                "include" => %{
                  "type" => "array",
                  "items" => %{"$ref" => "#/$defs/MatrixCellMap"}
                },
                "exclude" => %{
                  "type" => "array",
                  "items" => %{"$ref" => "#/$defs/MatrixCellMap"}
                }
              },
              "additionalProperties" => %{
                "type" => "array",
                "minItems" => 1,
                "items" => %{
                  "oneOf" => [
                    %{"type" => ["string", "number", "boolean"]},
                    %{
                      "type" => "array",
                      "minItems" => 1,
                      "maxItems" => 16,
                      "items" => %{"type" => "string"}
                    }
                  ]
                }
              }
            },
            "include" => %{
              "type" => "array",
              "items" => %{"$ref" => "#/$defs/MatrixCellMap"}
            },
            "exclude" => %{
              "type" => "array",
              "items" => %{"$ref" => "#/$defs/MatrixCellMap"}
            },
            "fail_fast" => %{"type" => "boolean", "default" => true},
            "max_parallel" => %{
              "type" => ["integer", "null"],
              "minimum" => 1,
              "maximum" => 1024
            }
          }
        },
        "PipelineBody" => %{
          "type" => "object",
          "required" => ["name"],
          "oneOf" => [
            %{"required" => ["steps"]},
            %{"required" => ["jobs"]}
          ],
          "additionalProperties" => false,
          "patternProperties" => %{"^x_" => %{}},
          "properties" => %{
            "$schema" => %{
              "type" => "string",
              "description" => "URL ou caminho opcional do JSON Schema do Wally West."
            },
            "name" => %{
              "type" => "string",
              "minLength" => 1,
              "maxLength" => 80
            },
            "env" => %{"$ref" => "#/$defs/EnvMap"},
            "branches" => %{
              "type" => "array",
              "items" => %{"type" => "string"}
            },
            "every_seconds" => %{
              "type" => ["integer", "null"],
              "minimum" => 1
            },
            "schedule" => %{
              "type" => ["object", "null"],
              "required" => ["cron"],
              "additionalProperties" => false,
              "properties" => %{
                "cron" => %{"type" => "string"},
                "timezone" => %{"type" => "string"}
              }
            },
            "concurrency" => %{
              "type" => ["object", "null"],
              "required" => ["group"],
              "additionalProperties" => false,
              "properties" => %{
                "group" => %{"type" => "string", "minLength" => 1, "maxLength" => 80},
                "cancel_in_progress" => %{"type" => "boolean", "default" => false}
              }
            },
            "on" => %{
              "type" => ["object", "null"],
              "additionalProperties" => false,
              "properties" => %{
                "push" => %{
                  "type" => "array",
                  "maxItems" => 32,
                  "items" => %{"type" => "string", "maxLength" => 128}
                },
                "merge_request" => %{
                  "type" => "array",
                  "maxItems" => 32,
                  "items" => %{"type" => "string", "maxLength" => 128}
                },
                "tag" => %{
                  "type" => "array",
                  "maxItems" => 32,
                  "items" => %{"type" => "string", "maxLength" => 128}
                },
                "paths" => %{
                  "type" => "array",
                  "maxItems" => 32,
                  "description" =>
                    "Globs de arquivos alterados que habilitam o disparo em push (ex.: apps/api/**).",
                  "items" => %{"type" => "string", "maxLength" => 128}
                },
                "pipeline" => %{
                  "type" => "object",
                  "required" => ["id", "status"],
                  "additionalProperties" => false,
                  "properties" => %{
                    "id" => %{"type" => "string", "minLength" => 1, "maxLength" => 80},
                    "status" => %{"type" => "string", "enum" => ["success"]}
                  }
                }
              }
            },
            "inputs" => %{
              "type" => ["object", "null"],
              "maxProperties" => 32,
              "description" =>
                "Mapa ergonômico de inputs tipados (açúcar sintático mutuamente exclusivo com parameters[]). Chaves lowercase/kebab são exportadas em UPPER_SNAKE_CASE no env da run.",
              "propertyNames" => %{
                "type" => "string",
                "pattern" => "^[A-Za-z][A-Za-z0-9_-]{0,63}$"
              },
              "additionalProperties" => %{"$ref" => "#/$defs/InputSpec"}
            },
            "parameters" => %{
              "type" => "array",
              "maxItems" => 32,
              "items" => %{"$ref" => "#/$defs/Parameter"}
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
            "acl" => %{
              "type" => ["object", "null"],
              "additionalProperties" => false,
              "properties" => %{
                "read" => %{
                  "type" => ["array", "null"],
                  "maxItems" => 16,
                  "items" => %{"type" => "string", "maxLength" => 64}
                },
                "operate" => %{
                  "type" => ["array", "null"],
                  "maxItems" => 16,
                  "items" => %{"type" => "string", "maxLength" => 64}
                }
              }
            },
            "runs_on" => %{"$ref" => "#/$defs/RunsOnTags"},
            "priority" => %{
              "type" => ["string", "null"],
              "enum" => ["critical-hotfix", "normal", "batch-nightly", nil]
            },
            "workspace_id" => %{
              "type" => ["string", "null"],
              "maxLength" => 64
            },
            "jobs" => %{
              "type" => "object",
              "minProperties" => 1,
              "maxProperties" => 64,
              "description" =>
                "Mapa ergonômico de jobs indexado por key (mutuamente exclusivo com steps[]).",
              "propertyNames" => %{
                "type" => "string",
                "pattern" => "^[a-z0-9][a-z0-9_-]{0,63}$"
              },
              "additionalProperties" => %{"$ref" => "#/$defs/Job"}
            },
            "steps" => %{
              "type" => "array",
              "minItems" => 1,
              "maxItems" => 64,
              "items" => %{"$ref" => "#/$defs/Step"}
            }
          }
        },
        "InputSpec" => %{
          "oneOf" => [
            %{"type" => ["string", "boolean"]},
            %{
              "type" => "object",
              "additionalProperties" => false,
              "patternProperties" => %{"^x_" => %{}},
              "properties" => %{
                "type" => %{
                  "type" => "string",
                  "enum" => ["string", "choice", "boolean"]
                },
                "options" => %{
                  "type" => "array",
                  "minItems" => 1,
                  "maxItems" => 32,
                  "items" => %{"type" => "string"}
                },
                "choices" => %{
                  "type" => "array",
                  "minItems" => 1,
                  "maxItems" => 32,
                  "items" => %{"type" => "string"}
                },
                "default" => %{
                  "type" => ["string", "boolean"]
                },
                "required" => %{"type" => "boolean"},
                "description" => %{"type" => "string", "maxLength" => 256}
              }
            }
          ]
        },
        "Parameter" => %{
          "type" => "object",
          "required" => ["name", "type"],
          "additionalProperties" => false,
          "properties" => %{
            "name" => %{
              "type" => "string",
              "pattern" => "^[A-Z][A-Z0-9_]{0,63}$"
            },
            "type" => %{
              "type" => "string",
              "enum" => ["string", "choice", "boolean"]
            },
            "choices" => %{
              "type" => "array",
              "minItems" => 1,
              "maxItems" => 32,
              "items" => %{"type" => "string"}
            },
            "options" => %{
              "type" => "array",
              "minItems" => 1,
              "maxItems" => 32,
              "items" => %{"type" => "string"}
            },
            "default" => %{
              "type" => ["string", "boolean"]
            },
            "required" => %{"type" => "boolean"},
            "description" => %{"type" => "string", "maxLength" => 256}
          }
        },
        "RunItem" => %{
          "oneOf" => [
            %{"type" => "string", "minLength" => 1},
            %{
              "type" => "array",
              "minItems" => 1,
              "description" =>
                "Vetor argv zero-escape: compilado sem word-splitting nem globbing, expandindo apenas ${VAR}, ${outputs.self.<key>} e ${outputs.<job>.<key>}.",
              "items" => %{"type" => "string"}
            },
            %{
              "type" => "object",
              "required" => ["script"],
              "additionalProperties" => false,
              "properties" => %{
                "script" => %{"type" => "string", "minLength" => 1, "maxLength" => 255},
                "args" => %{"type" => "array", "items" => %{"type" => "string"}}
              }
            },
            %{
              "type" => "object",
              "required" => ["cmd"],
              "additionalProperties" => false,
              "properties" => %{
                "cmd" => %{"type" => "string", "minLength" => 1},
                "args" => %{"type" => "array", "items" => %{"type" => "string"}}
              }
            }
          ]
        },
        "RunSpec" => %{
          "oneOf" => [
            %{"type" => "string", "minLength" => 1},
            %{
              "type" => "array",
              "minItems" => 1,
              "items" => %{"$ref" => "#/$defs/RunItem"}
            },
            %{
              "type" => "object",
              "required" => ["script"],
              "additionalProperties" => false,
              "properties" => %{
                "script" => %{"type" => "string", "minLength" => 1, "maxLength" => 255},
                "args" => %{"type" => "array", "items" => %{"type" => "string"}}
              }
            },
            %{
              "type" => "object",
              "required" => ["cmd"],
              "additionalProperties" => false,
              "properties" => %{
                "cmd" => %{"type" => "string", "minLength" => 1},
                "args" => %{"type" => "array", "items" => %{"type" => "string"}}
              }
            }
          ]
        },
        "StringOrStringList" => %{
          "oneOf" => [
            %{"type" => "string", "minLength" => 1},
            %{
              "type" => "array",
              "minItems" => 1,
              "maxItems" => 32,
              "items" => %{"type" => "string", "minLength" => 1}
            }
          ]
        },
        "StepWhen" => %{
          "type" => ["object", "null"],
          "additionalProperties" => false,
          "description" =>
            "Condição declarativa JSON avaliada no DAG sem expressões imperativas. Quando falsa, marca o step como skipped.",
          "properties" => %{
            "status" => %{
              "type" => "string",
              "enum" => ["success", "failure", "always"],
              "default" => "success"
            },
            "event" => %{"$ref" => "#/$defs/StringOrStringList"},
            "branch" => %{"$ref" => "#/$defs/StringOrStringList"},
            "tag" => %{"$ref" => "#/$defs/StringOrStringList"},
            "env" => %{
              "type" => "object",
              "maxProperties" => 32,
              "propertyNames" => %{
                "type" => "string",
                "pattern" => "^[A-Za-z_][A-Za-z0-9_]{0,63}$"
              },
              "additionalProperties" => %{
                "oneOf" => [
                  %{"type" => ["string", "boolean"]},
                  %{
                    "type" => "array",
                    "minItems" => 1,
                    "maxItems" => 32,
                    "items" => %{"type" => "string"}
                  }
                ]
              }
            },
            "outputs" => %{
              "type" => "object",
              "maxProperties" => 32,
              "propertyNames" => %{
                "type" => "string",
                "pattern" => "^[a-z0-9][a-z0-9_-]{0,63}\\.[A-Za-z_][A-Za-z0-9_-]{0,63}$"
              },
              "additionalProperties" => %{
                "oneOf" => [
                  %{"type" => ["string", "boolean"]},
                  %{
                    "type" => "array",
                    "minItems" => 1,
                    "maxItems" => 32,
                    "items" => %{"type" => "string"}
                  }
                ]
              }
            }
          }
        },
        "Job" => %{
          "allOf" => [%{"$ref" => "#/$defs/StepBase"}]
        },
        "Step" => %{
          "allOf" => [
            %{"$ref" => "#/$defs/StepBase"},
            %{"required" => ["key"]}
          ]
        },
        "StepBase" => %{
          "type" => "object",
          "additionalProperties" => false,
          "patternProperties" => %{"^x_" => %{}},
          "properties" => %{
            "key" => %{
              "type" => "string",
              "pattern" => "^[a-z0-9][a-z0-9_-]{0,63}$"
            },
            "name" => %{
              "type" => "string",
              "minLength" => 1,
              "maxLength" => 80
            },
            "run" => %{"$ref" => "#/$defs/RunSpec"},
            "commands" => %{
              "type" => "array",
              "description" =>
                "Comandos executados em uma única sessão POSIX /bin/sh com set -e (variáveis, export e cd persistem entre itens).",
              "items" => %{"$ref" => "#/$defs/RunItem"}
            },
            "script" => %{
              "type" => ["string", "null"],
              "maxLength" => 255,
              "description" => "Atalho para executar um arquivo de script relativo ao workspace."
            },
            "args" => %{
              "type" => ["array", "null"],
              "items" => %{"type" => "string"}
            },
            "workdir" => %{
              "type" => ["string", "null"],
              "maxLength" => 255,
              "description" =>
                "Subdiretório relativo ao workspace onde os comandos deste step serão executados (ex.: frontend, apps/api)."
            },
            "when" => %{"$ref" => "#/$defs/StepWhen"},
            "needs" => %{
              "type" => "array",
              "items" => %{"type" => "string"}
            },
            "image" => %{"type" => ["string", "null"], "maxLength" => 256},
            "network" => %{
              "type" => ["string", "null"],
              "enum" => ["none", "egress", nil]
            },
            "services" => %{
              "type" => ["array", "null"],
              "maxItems" => 4,
              "items" => %{"$ref" => "#/$defs/StepService"}
            },
            "env" => %{"$ref" => "#/$defs/EnvMap"},
            "timeout_seconds" => %{
              "type" => "integer",
              "minimum" => 10,
              "maximum" => 86_400,
              "default" => 60
            },
            "max_log_bytes" => %{
              "type" => ["integer", "null"],
              "minimum" => 1024
            },
            "if" => %{
              "type" => "string",
              "enum" => ["success", "always", "failure"],
              "default" => "success"
            },
            "continue_on_error" => %{"type" => "boolean", "default" => false},
            "paths" => %{
              "type" => "array",
              "items" => %{"type" => "string"}
            },
            "cache" => %{
              "type" => ["object", "null"],
              "required" => ["key_files", "paths"],
              "additionalProperties" => false,
              "properties" => %{
                "key_files" => %{
                  "type" => "array",
                  "minItems" => 1,
                  "items" => %{"type" => "string"}
                },
                "paths" => %{"type" => "array", "minItems" => 1, "items" => %{"type" => "string"}}
              }
            },
            "retry" => %{
              "type" => ["object", "null"],
              "required" => ["max", "on"],
              "additionalProperties" => false,
              "properties" => %{
                "max" => %{"type" => "integer", "minimum" => 0, "maximum" => 5},
                "on" => %{
                  "type" => "array",
                  "items" => %{"type" => "string", "enum" => ["exit_code", "timeout"]}
                }
              }
            },
            "reports" => %{
              "type" => ["object", "null"],
              "required" => ["junit"],
              "additionalProperties" => false,
              "properties" => %{
                "junit" => %{
                  "type" => "array",
                  "minItems" => 1,
                  "maxItems" => 16,
                  "items" => %{"type" => "string"}
                }
              }
            },
            "approval" => %{
              "oneOf" => [
                %{"type" => "boolean"},
                %{
                  "type" => "object",
                  "additionalProperties" => false,
                  "properties" => %{
                    "roles" => %{
                      "type" => "array",
                      "maxItems" => 32,
                      "items" => %{"type" => "string", "maxLength" => 64}
                    },
                    "forbid_trigger_author" => %{"type" => "boolean"},
                    "timeout_minutes" => %{
                      "type" => ["integer", "null"],
                      "minimum" => 1,
                      "maximum" => 10_080
                    }
                  }
                }
              ]
            },
            "runs_on" => %{"$ref" => "#/$defs/RunsOnTags"},
            "source" => %{
              "type" => ["object", "null"],
              "required" => ["provider", "repo", "revision"],
              "additionalProperties" => false,
              "properties" => %{
                "provider" => %{
                  "type" => "string",
                  "enum" => ["github", "gitlab", "bitbucket", "azuredevops"]
                },
                "repo" => %{"type" => "string"},
                "revision" => %{"type" => "string"}
              }
            },
            "uses" => %{"type" => ["string", "null"]},
            "with" => %{
              "type" => ["object", "null"],
              "additionalProperties" => %{
                "type" => ["string", "number", "boolean"]
              }
            },
            "strategy" => %{"$ref" => "#/$defs/StepStrategy"},
            "allow_dynamic_steps" => %{
              "type" => "boolean",
              "default" => false,
              "description" =>
                "Habilita emissão controlada de child DAGs (.wally.child.json) por este step (máx. 2 níveis; bloqueado em PRs de fork)."
            },
            "id_token" => %{
              "type" => ["string", "null"],
              "enum" => ["none", "write", nil],
              "default" => "none",
              "description" => "Permissão Workload Identity OIDC (none | write)."
            },
            "permissions" => %{
              "type" => ["object", "null"],
              "additionalProperties" => false,
              "properties" => %{
                "id_token" => %{
                  "type" => "string",
                  "enum" => ["none", "write"]
                }
              }
            },
            "environment" => %{
              "type" => ["string", "null"],
              "pattern" => "^[a-z0-9][a-z0-9._-]{0,63}$",
              "description" => "Slug opcional do ambiente de deploy (ex.: staging, production)."
            },
            "secrets" => %{
              "oneOf" => [
                %{"type" => "null"},
                %{"type" => "string", "enum" => ["inherit"]},
                %{
                  "type" => "array",
                  "maxItems" => 64,
                  "uniqueItems" => true,
                  "items" => %{
                    "type" => "string",
                    "pattern" => "^[A-Z][A-Z0-9_]{0,63}$"
                  }
                }
              ],
              "description" =>
                "Política Zero-Trust de repasse de segredos para reusable workflows cross-repo (padrão: nenhum segredo)."
            }
          }
        },
        "StepService" => %{
          "type" => "object",
          "required" => ["alias", "image"],
          "additionalProperties" => false,
          "properties" => %{
            "alias" => %{"type" => "string", "pattern" => "^[a-z][a-z0-9-]{0,31}$"},
            "image" => %{"type" => "string", "maxLength" => 256},
            "env" => %{
              "type" => "object",
              "additionalProperties" => %{"type" => "string"}
            }
          }
        }
      }
    }
  end
end
