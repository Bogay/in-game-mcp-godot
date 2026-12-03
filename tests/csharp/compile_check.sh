#!/bin/bash
# Compiles every C# file under addons/mcp_server against GodotSharp (Godot.NET.Sdk from NuGet).
# Needs the .NET SDK (8 or newer). Packages are cached in .tmp/ inside the repo, so it also
# works where the home directory and /tmp are not writable.
set -e
cd "$(dirname "$0")/../.."
if ! command -v dotnet > /dev/null; then
    echo "dotnet not found; skipping the C# compile check."
    exit 0
fi
export NUGET_PACKAGES="$PWD/.tmp/nuget-packages"
export DOTNET_CLI_HOME="$PWD/.tmp/dotnet-home"
export TMPDIR="$PWD/.tmp/dotnet-tmp"   # NuGet keeps lock files in the temp folder
mkdir -p "$TMPDIR"
export DOTNET_CLI_TELEMETRY_OPTOUT=1
export DOTNET_NOLOGO=1
export DOTNET_SKIP_FIRST_TIME_EXPERIENCE=1
dotnet build tests/csharp/CSharpCompileCheck.csproj -nologo -v quiet -o .tmp/csharp-out \
    -p:BaseIntermediateOutputPath="$PWD/.tmp/csharp-obj/"
