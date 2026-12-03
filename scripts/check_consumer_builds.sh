#!/usr/bin/env bash
# Exercise a consuming Mix application, not Grizzly's own config.exs.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
export ZWAVE_CORE_ROOT=$(realpath "${ZWAVE_CORE_ROOT:-$ROOT/../zipato-zwave-core}")
export GRIZZLY_ZWRAP_PATH=$(realpath "${GRIZZLY_ZWRAP_PATH:-$ROOT/../zwrap-rust}")
export TEST_GRIZZLY_PATH="$ROOT" MIX_ENV=prod MIX_TARGET=host
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
mkdir "$WORK/config"
cp "$ROOT/mix.lock" "$WORK/mix.lock"
# Reuse downloaded dependencies from the standalone validation, with separate
# build directories. Neither Grizzly's lock nor its config is modified.
ln -s "$ROOT/deps" "$WORK/deps"
cat > "$WORK/mix.exs" <<'ELIXIR'
defmodule GrizzlyConsumer.MixProject do
  use Mix.Project
  def project do
    [app: :grizzly_consumer, version: "0.1.0",
     deps: [{:grizzly, path: System.fetch_env!("TEST_GRIZZLY_PATH")}]]
  end
end
ELIXIR
cd "$WORK"
for profile in zipgateway zwrap; do
  if [[ "$profile" == zwrap ]]; then opposite=zipgateway; else opposite=zwrap; fi
  # Even a conflicting standalone selector must not override consuming config.
  export GRIZZLY_BACKEND=$opposite MIX_BUILD_PATH="$WORK/build-$profile"
  printf 'import Config\nconfig :grizzly, :backend, :%s\n' "$profile" > config/config.exs
  # Reproduce a dependency project opened before loadconfig. Reopening Mix's
  # cached module after config load must recompute, not freeze the old backend.
  elixir -e "
    Mix.start()
    Code.require_file(\"mix.exs\")
    path = System.fetch_env!(\"TEST_GRIZZLY_PATH\")
    Mix.Project.in_project(:grizzly, path, fn _ ->
      :zipgateway = Mix.Project.config()[:grizzly_backend]
    end)
    Mix.Task.run(\"loadconfig\")
    Mix.Project.clear_deps_cache()
    Mix.Project.in_project(:grizzly, path, fn _ ->
      :$profile = Mix.Project.config()[:grizzly_backend]
    end)
  "
  mix deps.get
  mix compile --warnings-as-errors
  mix run --no-start -e "
    expected = :$profile
    unless Grizzly.Backend.name() == expected, do: raise(\"wrong configured backend\")
    deps = Map.keys(Mix.Project.deps_paths())
    if expected == :zwrap do
      unless :zwrap in deps, do: raise(\"missing native dependency\")
      for app <- [:muontrap, :beam_notify, :ctr_drbg, :thousand_island] do
        if app in deps, do: raise(\"legacy dependency in native build\")
      end
      unless :code.which(Grizzly.ZIPGateway) == :non_existing, do: raise(\"legacy BEAM\")
      unless File.ls!(Application.app_dir(:grizzly, \"priv\")) == [], do: raise(\"legacy assets\")
    else
      if :zwrap in deps, do: raise(\"native dependency in legacy build\")
      unless :code.which(Grizzly.Backends.Zwrap) == :non_existing, do: raise(\"native BEAM\")
    end
    IO.puts(\"Consumer-configured #{expected} build passed\")
  "
done
