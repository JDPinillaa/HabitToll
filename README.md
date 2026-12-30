# HabitToll

Aplicación nativa para macOS (Swift + SwiftUI), inspirada en SelfControl, que mantiene bloqueado un sitio de distracción (en el MVP, Instagram y sus subdominios/variantes regionales) y lo desbloquea temporalmente durante 20 minutos únicamente cuando se completan los tres hábitos diarios: ducha fría, ir al gimnasio y estudiar 1 hora.

El sistema opera bajo un diseño **fail-closed** (bloqueo por defecto): sin una ventana de desbloqueo activa y verificada, el acceso permanece bloqueado, incluso tras cierres inesperados, errores de estado o reinicios del equipo.

---

## Principio de Premack

HabitToll está diseñada sobre el **principio de Premack** (psicología conductual): una conducta de alta probabilidad y recompensa inmediata (entrar a Instagram) funciona como reforzador contingente de conductas de menor probabilidad inicial pero alto valor a largo plazo (ducha fría, entrenar, estudiar).

En lugar de depender de prohibiciones rígidas o fuerza de voluntad constante, el sistema impone un «peaje» conductual explícito:

1. **Acceso bloqueado por defecto** al iniciar el día.
2. **Confirmación manual de los 3 hábitos diarios** (sistema de honor en el MVP).
3. **Desbloqueo temporal acotado** (20 minutos, una vez por día).
4. **Rebloqueo automático** al cumplirse `endTime`, con la aplicación abierta, cerrada o tras reiniciar macOS.

---

## Infraestructura y arquitectura

HabitToll separa el dominio puro de la interfaz y de la frontera privilegiada de macOS sin dependencias externas (solo Swift Standard Library, Foundation, Darwin y SwiftUI).

```text
HabitTollApp (SwiftUI, usuario local)
  ├── HabitTollViewModel (@MainActor) + AppDelegate (Timer 1s / didWake)
  ├── HabitTollEngineService (cola serial en segundo plano)
  │     └── Core.HabitTollEngine (reglas fail-closed + persistencia)
  │           ├── FileStateStore ──► ~/Library/Application Support/HabitToll/state.json
  │           └── Blocker.HostsBlocker ──► UnixSocketHelperClient
  │                                              │
  │                      /var/run/habittoll-helper.sock (JSON framing + getpeereid)
  ▼                                              ▼
HabitTollHelper (LaunchDaemon, root)
  ├── UnixSocketHelperServer (autenticación UID + deadline monotónico + concurrencia acotada)
  ├── HelperCoordinator (cola serial compartida entre socket y reconciliador)
  │     ├── AllowedDomainsExecutor (allowlist estricta de dominios de Instagram)
  │     ├── LocalHostsOperationExecutor
  │     │     ├── FileSystemHostsStore (flock + backup en /var/backups/habittoll + copyfile/rename)
  │     │     │     └── /etc/hosts (solo bloque # HABIT-TOLL START ... # HABIT-TOLL END)
  │     │     └── SystemDNSFlusher (/usr/bin/dscacheutil + /usr/bin/killall -HUP mDNSResponder)
  │     └── DaemonReconciler (lectura segura cada 15s de state.json; rebloquea tras reinicios)
```

### Módulos del paquete

| Módulo | Ruta | Responsabilidad |
|--------|------|-----------------|
| `Core` | `Sources/Core` | Máquina de estados *fail-closed*, hábitos, ventana de desbloqueo (`endTime`), reinicio diario y contratos (`Clock`, `Blocker`, `StateStore`). Sin dependencias del sistema. |
| `Blocker` | `Sources/Blocker` | Validación estricta de dominios, expansión de subdominios/ccTLD, edición aislada de `# HABIT-TOLL START/END` (IPv4 `0.0.0.0` + IPv6 `::`), transacciones con `flock`, preservación de metadatos y flush DNS. |
| `HelperCore` | `Sources/HelperCore` | Protocolo IPC sobre Unix domain socket, autenticación por peer UID (`getpeereid`), allowlist de dominios, `FileStateStore` acotado (`O_NOFOLLOW`/`S_IFREG`) y `DaemonReconciler`. |
| `HabitTollHelper` | `Sources/Helper` | Ejecutable del `LaunchDaemon` con `/etc/hosts` y `/var/backups/habittoll` fijados en código (nunca configurables por el cliente). |
| `HabitTollApp` | `Sources/App` | Interfaz macOS en SwiftUI (textos en español), estado explícito de verificación (`.unverified` / `.blockedConfirmed` / `.unlockedConfirmed`) y servicio asíncrono fuera de `@MainActor`. |
| `Tests` | `Tests/*` | Pruebas unitarias XCTest (`CoreTests`, `BlockerTests`, `HelperTests`, `AppTests`). Nunca modifican `/etc/hosts`, el firewall ni `/Library/LaunchDaemons`. |

### Garantías clave de seguridad

- **Frontera cerrada:** el helper solo acepta operaciones definidas (`block` / `unblock`) sobre dominios de la allowlist configurada; nunca ejecuta comandos arbitrarios ni edita rutas externas a `/etc/hosts`.
- **Integridad de `/etc/hosts`:** toda escritura se serializa con `flock`, crea un respaldo previo en `/var/backups/habittoll`, preserva líneas externas y metadatos del archivo, y falla cerrado si detecta marcadores malformados.
- **Supervivencia a cierres y reinicios:** `/etc/hosts` persiste en disco y el `LaunchDaemon` evalúa `state.json` en modo solo lectura cada 15 segundos y al arrancar el sistema para reaplicar el bloqueo apenas vence `endTime`.

---

## Guía rápida: build, instalación y restauración

> **Requisitos:** macOS 13 o superior y Swift 6 (Xcode o Xcode Command Line Tools). Todos los comandos se ejecutan desde la raíz del repositorio.

### 1. Compilar y ejecutar pruebas (sin privilegios)

Las pruebas usan relojes inyectables, directorios y sockets temporales; nunca tocan `/etc/hosts`.

```bash
swift test
swift build -c release --product HabitTollHelper
swift build -c release --product HabitTollApp
```

### 2. Instalar el helper privilegiado (`LaunchDaemon`)

Este paso instala el binario en `/Library/PrivilegedHelperTools/com.habittoll.helper`, crea el plist en `/Library/LaunchDaemons/com.habittoll.helper.plist` asociado a tu usuario local y levanta el servicio:

```bash
sudo ./scripts/install-helper.sh
```

### 3. Ejecutar la aplicación

```bash
.build/release/HabitTollApp
```

También puedes ejecutarla en modo desarrollo con `swift run HabitTollApp`.

### 4. Restaurar `/etc/hosts` y desinstalar el helper

- **Quitar el bloqueo de `/etc/hosts`** (crea un respaldo previo, elimina únicamente el bloque `# HABIT-TOLL START ... # HABIT-TOLL END` y vacía la caché DNS):

  ```bash
  sudo ./scripts/restore-hosts.sh
  ```

- **Restaurar desde un respaldo específico** (útil si los marcadores de `/etc/hosts` quedaron dañados):

  ```bash
  ls -la /var/backups/habittoll
  sudo ./scripts/restore-hosts.sh --from-backup /var/backups/habittoll/<archivo>.bak
  ```

- **Desinstalar el `LaunchDaemon`** (detiene el servicio y elimina el binario, el plist y el socket):

  ```bash
  sudo ./scripts/uninstall-helper.sh
  ```

### Checklist de verificación

- [ ] `swift test` pasa en verde sin advertencias.
- [ ] `sudo ./scripts/install-helper.sh` confirma el inicio del servicio y la creación de `/var/run/habittoll-helper.sock`.
- [ ] Al abrir `HabitTollApp`, el encabezado muestra **Instagram bloqueado** (sin banner de error).
- [ ] `sudo ./scripts/restore-hosts.sh` restaura el acceso y conserva las entradas externas de `/etc/hosts`.
