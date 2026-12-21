# Minecraft Java server (Paper) with Bedrock support through Geyser, for a
# Discord community. Public, without a whitelist.
#
# Players connect straight to a MetalLB address: the game is not HTTP, so
# Traefik, Cloudflare, CrowdSec and Coraza are not involved. docs/security.md
# describes what protects it instead.
#
# World, plugin data and player data live on one iSCSI volume.

locals {
  labels = {
    "app.kubernetes.io/name" = "minecraft"
  }

  image = "itzg/minecraft-server:${var.image_tag}@${var.image_digest}"

  # UID and GID of the minecraft user in the image.
  uid = 1000

  ports = {
    java    = 25565
    bedrock = 19132
    voice   = 24454
    metrics = 9150
  }

  # The complete list: prepare.sh removes every other jar. All except
  # BackpackPlus list Minecraft 26.3 as supported (checked 2026-12-17). Paper
  # brings its own spark, so it is not here.
  plugins = {
    LuckPerms = {
      version  = "5.5.95"
      checksum = "4d9fab157dafa710fb3277b2b5ade1d01590e14cef17e0210acc36360aa3d5a0987d5878424c8c4f643ea1922870c63e2026180092a49cf33d6eaa0db111648f"
      url      = "https://cdn.modrinth.com/data/Vebnzrzj/versions/kDV5uNjT/LuckPerms-Bukkit-5.5.95.jar"
    }
    CoreProtect = {
      version  = "25.0"
      checksum = "b133bc0b06f267928a8ba0ce2e7ac8fea657db234b06185fa6ab620b5366f2688eaff7ba2a88d64c418d86c0fe1f7ce0211bc0cd38dd522288aa03010b17b911"
      url      = "https://cdn.modrinth.com/data/Lu3KuzdV/versions/PTDli43x/CoreProtect-CE-25.0.jar"
    }
    GrimAC = {
      version  = "2.3.74"
      checksum = "3ac8793dccccc05b6ed671cdaea0fdc3309240ceb9fd6d6dee1c35a6aa8ea58be95e0e929278e56a604a6ce3dd1db4ac882510d473b09a91e9635fdb934b424a"
      url      = "https://cdn.modrinth.com/data/LJNGWSvH/versions/baDrVvfo/grimac-bukkit-2.3.74.jar"
    }
    Kryptonite = {
      version  = "2.1.1"
      checksum = "77ff7229f3b345f8bbe552bd31c8978e677392aa049df72672436d5ee0df02db4e748a88c7cd2c1f55d8006e17fe80bd82099d35d10b8be808dd730b2f5bfae8"
      url      = "https://cdn.modrinth.com/data/pzeAlzJ3/versions/98qF21uS/kryptonite-2.1.1.jar"
    }
    Chunky = {
      version  = "1.5.120"
      checksum = "27437952d829682fd8b066244ce1de236f13ebc7d6bdb8ae766bcc7b9bb440dd661c6a00971b080531066d61b03fc921011a5b32e5dcf517ae95911b09ee4182"
      url      = "https://cdn.modrinth.com/data/fALzjamp/versions/IGu4woND/Chunky-Paper-1.5.120.jar"
    }
    # Lets newer Java clients join, and Geyser, which speaks the newest
    # Java protocol.
    ViaVersion = {
      version  = "5.13.2"
      checksum = "0d296ca31012ebe50d35c34a218be10291d1f670c7ae2b63a5adcb817fdb2607b0a6e3a880c6c7da3ce59e6ebfae5e8fc0649a0e5a8953046ecba3a4e1da0db2"
      url      = "https://cdn.modrinth.com/data/P1OZGk5p/versions/kKCCUxhD/ViaVersion-5.13.2.jar"
    }
    ViaBackwards = {
      version  = "5.13.2"
      checksum = "6ac2e023ece0e9b2d4a5400fe2ca48a899a5049b5a446e2bdcc0b4e3b9d5f7167b47e546f5ca755e54dbb3ae1265ecf85f75350c5da915bd7ff38fde3749c33b"
      url      = "https://cdn.modrinth.com/data/NpvuJQoq/versions/dEwi3U1a/ViaBackwards-5.13.2.jar"
    }
    # Bedrock clients update themselves, so this needs a newer build after
    # most Bedrock releases. GeyserMC publishes sha256 only.
    Geyser = {
      version  = "2.12.2 build 1342"
      checksum = "b1344de7ba0e01519e203f0172c4e3550b171a3e1bbf57199532c2394d70f156"
      url      = "https://download.geysermc.org/v2/projects/geyser/versions/2.12.2/builds/1342/downloads/spigot"
    }
    Floodgate = {
      version  = "2.2.5 build 143"
      checksum = "139e2cf7fbe5cc58f2533c1fc560395cbf1b7cd304667c6b19537e1486c628f1"
      url      = "https://download.geysermc.org/v2/projects/floodgate/versions/2.2.5/builds/143/downloads/spigot"
    }
    NoChatReports = {
      version  = "2.7.9"
      checksum = "5a2fd62bc8a7da1771c0dce4869ec0d3f21bad90e8e621db1491577339c9d2626a7a149b89ec3ac675d88589eb9634a4af4e01b3c5809013984378d6175d3530"
      url      = "https://cdn.modrinth.com/data/XRJBgd3p/versions/4f2MN2uC/NoChatReports-2.7.9.jar"
    }
    # Lists support up to 26.2. It loaded without errors on 26.3.
    BackpackPlus = {
      version  = "3.2.0"
      checksum = "e2385aab904864957ec1063f4faa9c553ad8e68604cb719a74b8a3a03c7459b628f82b10e7f4a56768ee77511129a0884bda7d4168074d26cec10448ce80ff5f"
      url      = "https://cdn.modrinth.com/data/lDAFcnRN/versions/vsRfbexG/BackpackPlus-3.2.0-all.jar"
    }
    SetHome = {
      version  = "6.3"
      checksum = "9c3dded42e68be8ca1a2de06bd5dc47c4e8bbab168d108cd3ce7331a309e9e212a626dac891c5281ef8b7d4c3e26889965fa9c61e170a6aaf5f542736c355d38"
      url      = "https://cdn.modrinth.com/data/1apsbntF/versions/O0IwFbmQ/sethome-6.3-SNAPSHOT.jar"
    }
    SimpleTPA = {
      version  = "1.6"
      checksum = "69622770dfb43047eb57fd3a5ba5084f039014c84a758ed0a178bc515cbe8b85d2f665fa90835e4863e3d435e203e3e89723274f463573e2933026850bd90bae"
      url      = "https://cdn.modrinth.com/data/6t5Ziqmz/versions/8c0t1yco/SimpleTPA-Paper-1.6.jar"
    }
    ClickVillagers = {
      version  = "1.6.4"
      checksum = "281e8bb744ccf0fd1b55f47e90220b03d2591d4f4593b3fc1341308890113d9bfe53e3d9abc74fa0b9251cdadab4713c61ecc7fbe80ee3c25d731e3332f34b0f"
      url      = "https://cdn.modrinth.com/data/BITzwT7B/versions/doOhiqAV/ClickVillagers-paper-1.6.4.jar"
    }
    FarmProtect = {
      version  = "1.1"
      checksum = "ff919055da83a41469f0d9b32eec3cc55bf857ff95c79926655c842c22056391c61b9b3014d2639b97860998aad924c3972a71acf12915331c03283d16da4378"
      url      = "https://cdn.modrinth.com/data/8J9TtDyT/versions/olAChofR/FarmProtect-1.1.jar"
    }
    FasterMinecarts = {
      version  = "1.0"
      checksum = "765716c9a0ed202420230058334e4707caba4a590ec0dc19e7a434babd4786e33ea71b7feb5f53297c6fed3d5d80704b06e1e7f413c135a8c99d65f05aea1ec7"
      url      = "https://cdn.modrinth.com/data/QHYUJ5Ea/versions/KVAA16Qo/FasterMinecarts-1.0.jar"
    }
    # Keep inventory only for players with the betterkeepinventory.keep
    # permission (granted with LuckPerms); see keep_inventory_config.
    BetterKeepInventory = {
      version  = "2.1.1"
      checksum = "45e3905d0e68df33dc921857477dc2ab3af04c7bc8bb61642d2397c224086f9e34345d957d8182c86de9488e507ec5f71ca23a9d1564954fd85e58227f11f968"
      url      = "https://cdn.modrinth.com/data/AJP9kwFS/versions/I31QOgfP/BetterKeepInventory-paper-2.1.1.jar"
    }
    # Paper Attribute Swap Fix: the renamed "Fiojf's Attribute Swap Fix" (FAF)
    # of the old server (same Modrinth project and GitHub account).
    PASF = {
      version  = "1.1.1"
      checksum = "eb990443503126a8d0079a1a2eaf544172d236e8d71c357ec2f57e0ce4c6f23c92cf58ea9d72c9a082074bf9d62b6e004908d7aad40de1bb47c4bdf889056fb8"
      url      = "https://cdn.modrinth.com/data/CKXh317S/versions/v1NpIPuU/pasf-1.1.1-paper26.3.jar"
    }
    SimpleVoiceChat = {
      version  = "2.6.25"
      checksum = "2d756e38825428e5bcb00b4dd87773bff6d07ffb4c54d33b9f34de46bf517cc1951ffa0ef3732611753f9b1f9e17add3bec1cec5c113a4e903a0fbd10be2fcd6"
      url      = "https://cdn.modrinth.com/data/9eGKb6K1/versions/5OqsnSs7/voicechat-bukkit-2.6.25.jar"
    }
  }

  # World generation. A world keeps the datapacks it was created with: adding
  # one needs a new world (level_name), and removing one breaks the world.
  datapacks = {
    Terralith = {
      version  = "2.6.5"
      checksum = "edc75fb0be5d009590d16d0d96ef73fc2e87c3edd3c5b4d80589070a636beeaf4ea202ee3cffaa06ad68a615bbb03e924cd3e173cbd649fb47b5ec6fc74c2482"
      url      = "https://cdn.modrinth.com/data/8oi3bsk5/versions/fqnsIp6d/Terralith_v2.6.5%2B26.3.zip"
    }
  }

  # Applied by the image to the server's own files at every start.
  patches = {
    "allow-end.json" = jsonencode({
      file = "/data/bukkit.yml"
      ops = [{
        "$set" = {
          path         = "$.settings.allow-end"
          value        = var.allow_end
          "value-type" = "bool"
        }
      }]
    })
  }

  # The old server's value; the plugin's default is 1.2 and the game's 0.4.
  faster_minecarts_config = yamlencode({
    "max-speed" = 4.8
  })

  # Players with betterkeepinventory.keep keep items and XP on every death;
  # everyone else drops them. The keep_inventory game rule must stay false,
  # or it applies to everyone.
  keep_inventory_config = yamlencode({
    "require-permission"            = true
    "keep-on-player-death"          = true
    "keep-on-natural-death"         = true
    "keep-on-mob-death"             = true
    "keep-on-suicide"               = true
    "keep-inventory-items-on-death" = true
    "keep-exp-on-death"             = 1.0
    "worlds"                        = {}
  })

  # GrimAC's complete discord.yml (2.3.74 defaults), so the webhook URL comes
  # from a Secret and is not written to the data volume.
  grim_discord_config = yamlencode({
    "enabled"                    = var.grim_discord_webhook_url != null
    "webhook"                    = var.grim_discord_webhook_url != null ? var.grim_discord_webhook_url : ""
    "disable-webhook-validation" = false
    "embed-title"                = "**Grim Alert**"
    "embed-color"                = "#00FFFF"
    "include-timestamp"          = true
    "backtick-replacement-char"  = "ˋ"
    "violation-content" = [
      "**Player**: `%player%`",
      "**Check**: %check%",
      "**Violations**: %violations%",
      "**Client Version**: %version%",
      "**Brand**: `%brand%`",
      "**Ping**: %ping%",
      "**TPS**: %tps%",
    ]
    "config-flavor"  = "V2"
    "config-version" = 1
  })

  # The server's own file format.
  banned_players = jsonencode([
    for ban in var.banned_players : {
      uuid    = ban.uuid
      name    = ban.name
      created = "2026-12-17 00:00:00 +0000"
      source  = "Old server"
      expires = "forever"
      reason  = ban.reason
    }
  ])

  banned_ips = jsonencode([
    for ban in var.banned_ips : {
      ip      = ban.ip
      created = "2026-12-17 00:00:00 +0000"
      source  = "Old server"
      expires = "forever"
      reason  = ban.reason
    }
  ])

  secret_revision = parseint(substr(sha256(join(":", [
    var.rcon_password,
    local.grim_discord_config,
    local.banned_players,
    local.banned_ips,
  ])), 0, 8), 16)
}

# Restricted: the image runs as its minecraft user (UID 1000) when it is not
# started as root, with no capabilities and no privilege escalation.
resource "kubernetes_namespace_v1" "minecraft" {
  metadata {
    name = var.namespace

    labels = {
      "pod-security.kubernetes.io/enforce" = "restricted"
      "pod-security.kubernetes.io/audit"   = "restricted"
      "pod-security.kubernetes.io/warn"    = "restricted"
    }
  }
}

# ---------------------------------------------------------------------------
# Secrets and configuration
# ---------------------------------------------------------------------------

# The ban lists are in here because they hold player names and IP addresses.
resource "kubernetes_secret_v1" "minecraft" {
  metadata {
    name      = "minecraft-secrets"
    namespace = kubernetes_namespace_v1.minecraft.metadata[0].name
  }

  type = "Opaque"

  data_wo = {
    RCON_PASSWORD         = var.rcon_password
    "discord.yml"         = local.grim_discord_config
    "banned-players.json" = local.banned_players
    "banned-ips.json"     = local.banned_ips
  }

  data_wo_revision = local.secret_revision
}

resource "kubernetes_config_map_v1" "patches" {
  metadata {
    name      = "minecraft-patches"
    namespace = kubernetes_namespace_v1.minecraft.metadata[0].name
  }

  data = local.patches
}

resource "kubernetes_config_map_v1" "keep_inventory" {
  metadata {
    name      = "minecraft-keep-inventory"
    namespace = kubernetes_namespace_v1.minecraft.metadata[0].name
  }

  data = {
    "config.yml" = local.keep_inventory_config
  }
}

resource "kubernetes_config_map_v1" "faster_minecarts" {
  metadata {
    name      = "minecraft-faster-minecarts"
    namespace = kubernetes_namespace_v1.minecraft.metadata[0].name
  }

  data = {
    "config.yml" = local.faster_minecarts_config
  }
}

# ---------------------------------------------------------------------------
# Storage
# ---------------------------------------------------------------------------

# World, player data, plugin data and jars. The StorageClass keeps the volume
# (Retain), creates it thin and mounts it with discard.
resource "kubernetes_persistent_volume_claim_v1" "data" {
  metadata {
    name      = "minecraft-data"
    namespace = kubernetes_namespace_v1.minecraft.metadata[0].name
  }

  spec {
    access_modes       = ["ReadWriteOnce"]
    storage_class_name = var.storage_class_name

    resources {
      requests = {
        storage = var.storage_size
      }
    }
  }
}

# ---------------------------------------------------------------------------
# Deployment
# ---------------------------------------------------------------------------

resource "kubernetes_deployment_v1" "minecraft" {
  metadata {
    name      = "minecraft"
    namespace = kubernetes_namespace_v1.minecraft.metadata[0].name
    labels    = local.labels
  }

  spec {
    replicas = 1

    # One writer on a ReadWriteOnce volume: stop the old pod first.
    strategy {
      type = "Recreate"
    }

    selector {
      match_labels = local.labels
    }

    template {
      metadata {
        labels = local.labels

        # Both are mounted with subPath or read from the environment, so a
        # change does not reach a running pod. It rolls the pod instead.
        annotations = {
          "checksum/patches"          = sha256(jsonencode(local.patches))
          "checksum/faster-minecarts" = sha256(local.faster_minecarts_config)
          "checksum/keep-inventory"   = sha256(local.keep_inventory_config)
          "checksum/secrets"          = tostring(local.secret_revision)
        }
      }

      spec {
        automount_service_account_token = false
        enable_service_links            = false

        # Time to save the world after SIGTERM (STOP_DURATION below).
        termination_grace_period_seconds = 120

        security_context {
          run_as_non_root        = true
          run_as_user            = local.uid
          run_as_group           = local.uid
          fs_group               = local.uid
          fs_group_change_policy = "OnRootMismatch"

          seccomp_profile {
            type = "RuntimeDefault"
          }
        }

        affinity {
          node_affinity {
            required_during_scheduling_ignored_during_execution {
              node_selector_term {
                match_expressions {
                  key      = "kubernetes.io/hostname"
                  operator = "In"
                  values   = var.nodes
                }
              }
            }
          }
        }

        # Plugins, datapacks and ban lists; see the script.
        init_container {
          name              = "prepare"
          image             = local.image
          image_pull_policy = "IfNotPresent"
          command           = ["bash", "-c", file("${path.module}/prepare.sh"), "prepare.sh"]
          args = flatten([
            [for name, plugin in local.plugins : ["plugins/${name}.jar", plugin.checksum, plugin.url]],
            [for name, pack in local.datapacks : ["${var.level_name}/datapacks/${name}.zip", pack.checksum, pack.url]],
          ])

          resources {
            requests = {
              cpu    = "50m"
              memory = "64Mi"
            }

            limits = {
              memory = "256Mi"
            }
          }

          security_context {
            allow_privilege_escalation = false
            read_only_root_filesystem  = true
            run_as_non_root            = true

            capabilities {
              drop = ["ALL"]
            }
          }

          volume_mount {
            name       = "data"
            mount_path = "/data"
          }

          volume_mount {
            name       = "seed"
            mount_path = "/seed"
            read_only  = true
          }
        }

        container {
          name              = "minecraft"
          image             = local.image
          image_pull_policy = "IfNotPresent"

          port {
            name           = "java"
            container_port = local.ports.java
            protocol       = "TCP"
          }

          port {
            name           = "bedrock"
            container_port = local.ports.bedrock
            protocol       = "UDP"
          }

          port {
            name           = "bedrock-signal"
            container_port = local.ports.bedrock
            protocol       = "TCP"
          }

          port {
            name           = "voice"
            container_port = local.ports.voice
            protocol       = "UDP"
          }

          port {
            name           = "rcon"
            container_port = var.rcon_port
            protocol       = "TCP"
          }

          # The image writes these to server.properties at every start.
          dynamic "env" {
            for_each = merge({
              EULA          = "TRUE"
              TYPE          = "PAPER"
              VERSION       = var.minecraft_version
              PAPER_BUILD   = tostring(var.paper_build)
              MEMORY        = var.heap_size
              STOP_DURATION = "90"

              # G1 settings for Minecraft. They also claim the whole heap at
              # the start, so a node without enough memory shows it right away.
              USE_AIKAR_FLAGS = "TRUE"

              LEVEL               = var.level_name
              MOTD                = var.motd
              MODE                = "survival"
              DIFFICULTY          = "hard"
              MAX_PLAYERS         = tostring(var.max_players)
              VIEW_DISTANCE       = "8"
              SIMULATION_DISTANCE = "4"
              SPAWN_PROTECTION    = "16"
              ONLINE_MODE         = "TRUE"
              ENABLE_WHITELIST    = var.ops_only ? "TRUE" : "FALSE"

              # Added to ops.json at every start; ops made in the game stay.
              OPS = join(",", var.ops)

              # NoChatReports removes the chat signatures.
              ENFORCE_SECURE_PROFILE = "FALSE"

              # The address Geyser tells Bedrock clients to connect to. It
              # cannot find it itself: the network policy blocks STUN. The name
              # must resolve when the server starts, or Bedrock stays off.
              GEYSER_BEDROCK_SIGNALING_ADVERTISE_ADDRESSES = var.public_hostname

              PATCH_DEFINITIONS = "/patches"

              ENABLE_RCON = "TRUE"
              RCON_PORT   = tostring(var.rcon_port)
              }, var.ops_only ? {
              WHITELIST = join(",", var.ops)
            } : {})

            content {
              name  = env.key
              value = env.value
            }
          }

          env {
            name = "RCON_PASSWORD"

            value_from {
              secret_key_ref {
                name = kubernetes_secret_v1.minecraft.metadata[0].name
                key  = "RCON_PASSWORD"
              }
            }
          }

          # No CPU limit: throttling shows up as lag. The memory above the heap
          # is for the JVM itself, Geyser and network buffers.
          resources {
            requests = {
              cpu    = var.cpu_request
              memory = var.memory_request
            }

            limits = {
              memory = var.memory_limit
            }
          }

          # mc-health asks the server for its status, like a client does. The
          # first start generates the world, so it gets 15 minutes.
          startup_probe {
            exec {
              command = ["mc-health"]
            }

            initial_delay_seconds = 30
            period_seconds        = 10
            timeout_seconds       = 10
            failure_threshold     = 90
          }

          readiness_probe {
            exec {
              command = ["mc-health"]
            }

            period_seconds    = 15
            timeout_seconds   = 10
            failure_threshold = 4
          }

          # Five minutes without an answer. A shorter limit would restart the
          # server during a lag spike.
          liveness_probe {
            exec {
              command = ["mc-health"]
            }

            period_seconds    = 30
            timeout_seconds   = 10
            failure_threshold = 10
          }

          security_context {
            allow_privilege_escalation = false
            run_as_non_root            = true

            capabilities {
              drop = ["ALL"]
            }
          }

          volume_mount {
            name       = "data"
            mount_path = "/data"
          }

          volume_mount {
            name       = "patches"
            mount_path = "/patches"
            read_only  = true
          }

          volume_mount {
            name       = "keep-inventory"
            mount_path = "/data/plugins/BetterKeepInventory/config.yml"
            sub_path   = "config.yml"
            read_only  = true
          }

          volume_mount {
            name       = "faster-minecarts"
            mount_path = "/data/plugins/FasterMinecarts/config.yml"
            sub_path   = "config.yml"
            read_only  = true
          }

          volume_mount {
            name       = "grim-discord"
            mount_path = "/data/plugins/GrimAC/discord.yml"
            sub_path   = "discord.yml"
            read_only  = true
          }
        }

        # Asks the server for its status, like a client does, and gives the
        # number of players to Prometheus. mc-monitor is part of the image.
        container {
          name              = "status-exporter"
          image             = local.image
          image_pull_policy = "IfNotPresent"
          command           = ["mc-monitor", "export-for-prometheus"]
          args = [
            "-servers", "localhost:${local.ports.java}",
            "-port", tostring(local.ports.metrics),
            "-timeout", "5s",
          ]

          port {
            name           = "metrics"
            container_port = local.ports.metrics
            protocol       = "TCP"
          }

          resources {
            requests = {
              cpu    = "10m"
              memory = "32Mi"
            }

            limits = {
              memory = "64Mi"
            }
          }

          security_context {
            allow_privilege_escalation = false
            read_only_root_filesystem  = true
            run_as_non_root            = true

            capabilities {
              drop = ["ALL"]
            }
          }
        }

        volume {
          name = "data"

          persistent_volume_claim {
            claim_name = kubernetes_persistent_volume_claim_v1.data.metadata[0].name
          }
        }

        volume {
          name = "patches"

          config_map {
            name = kubernetes_config_map_v1.patches.metadata[0].name
          }
        }

        volume {
          name = "keep-inventory"

          config_map {
            name = kubernetes_config_map_v1.keep_inventory.metadata[0].name
          }
        }

        volume {
          name = "faster-minecarts"

          config_map {
            name = kubernetes_config_map_v1.faster_minecarts.metadata[0].name
          }
        }

        volume {
          name = "grim-discord"

          secret {
            secret_name = kubernetes_secret_v1.minecraft.metadata[0].name

            items {
              key  = "discord.yml"
              path = "discord.yml"
            }
          }
        }

        volume {
          name = "seed"

          secret {
            secret_name = kubernetes_secret_v1.minecraft.metadata[0].name

            items {
              key  = "banned-players.json"
              path = "banned-players.json"
            }

            items {
              key  = "banned-ips.json"
              path = "banned-ips.json"
            }
          }
        }
      }
    }
  }

  # `kubectl rollout restart` sets this annotation. Ignoring it means a
  # manual restart causes no drift and no second restart on the next apply.
  lifecycle {
    ignore_changes = [
      spec[0].template[0].metadata[0].annotations["kubectl.kubernetes.io/restartedAt"],
    ]
  }

  timeouts {
    create = "20m"
    update = "20m"
  }
}

# ---------------------------------------------------------------------------
# Services
# ---------------------------------------------------------------------------

# The public ports. Local keeps the players' real addresses, which IP bans
# and GrimAC need.
resource "kubernetes_service_v1" "game" {
  metadata {
    name      = "minecraft"
    namespace = kubernetes_namespace_v1.minecraft.metadata[0].name
    labels    = local.labels

    annotations = {
      "metallb.io/loadBalancerIPs" = var.load_balancer_ip
    }
  }

  spec {
    type                    = "LoadBalancer"
    external_traffic_policy = "Local"
    selector                = local.labels

    port {
      name        = "java"
      port        = local.ports.java
      target_port = "java"
      protocol    = "TCP"
    }

    port {
      name        = "bedrock"
      port        = local.ports.bedrock
      target_port = "bedrock"
      protocol    = "UDP"
    }

    # Bedrock clients find the server over TCP (NetherNet signaling) and then
    # play over UDP, on the same port number.
    port {
      name        = "bedrock-signal"
      port        = local.ports.bedrock
      target_port = "bedrock-signal"
      protocol    = "TCP"
    }

    port {
      name        = "voice"
      port        = local.ports.voice
      target_port = "voice"
      protocol    = "UDP"
    }
  }

  # MetalLB adds this annotation itself.
  lifecycle {
    ignore_changes = [
      metadata[0].annotations["metallb.io/ip-allocated-from-pool"],
    ]
  }
}

# RCON (n8n) and metrics (Prometheus), inside the cluster only.
resource "kubernetes_service_v1" "internal" {
  metadata {
    name      = "minecraft-internal"
    namespace = kubernetes_namespace_v1.minecraft.metadata[0].name

    labels = merge(local.labels, {
      "app.kubernetes.io/component" = "internal"
    })
  }

  spec {
    type     = "ClusterIP"
    selector = local.labels

    port {
      name        = "rcon"
      port        = var.rcon_port
      target_port = "rcon"
      protocol    = "TCP"
    }

    port {
      name        = "metrics"
      port        = local.ports.metrics
      target_port = "metrics"
      protocol    = "TCP"
    }
  }
}

resource "kubernetes_manifest" "service_monitor" {
  manifest = {
    apiVersion = "monitoring.coreos.com/v1"
    kind       = "ServiceMonitor"

    metadata = {
      name      = "minecraft"
      namespace = kubernetes_namespace_v1.minecraft.metadata[0].name

      labels = {
        # Must match serviceMonitorSelector on the Prometheus CR.
        release = "prometheus-operator"
      }
    }

    spec = {
      jobLabel = "app.kubernetes.io/name"

      selector = {
        matchLabels = {
          "app.kubernetes.io/component" = "internal"
        }
      }

      endpoints = [
        {
          port     = "metrics"
          interval = "30s"
        }
      ]
    }
  }
}
