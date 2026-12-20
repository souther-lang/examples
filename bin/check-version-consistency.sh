#!/usr/bin/env bash
# Fail if a version declared in more than one place is not identical everywhere. Four are: the
# Souther compiler, the build plugins, Raoh, and Spring Boot. The root pom's properties are the
# authority, because that is what the Maven build resolves; the builds outside Maven — the Clojure
# account example's deps.edn and the Kotlin issuetracker example's build.gradle.kts — and the snippets
# in the README have to agree with it. This is the guardrail against a bump landing in some files and
# being forgotten in others. CI runs this, and bin/set-version.sh runs it after it writes.
#
# Each place is read by what it declares and not by how it is laid out: white space and line breaks
# between XML elements are allowed, and a place that declares nothing reads as empty, which is drift.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"

# The first capture of <pattern> in <file>, read whole, or nothing. \s and . in a pattern span lines.
first() { # <file> <pattern>
  perl -0777 -ne "print \$1 if m{$2}s" "$1"
}

property() { # <name>
  first pom.xml "<properties>.*?<\Q$1\E>\s*([^<\s]+)\s*</\Q$1\E>"
}

core="$(property souther.version)"
plugin="$(property souther.plugin.version)"
raoh="$(property raoh.version)"
boot="$(property spring-boot.version)"
for pair in "souther.version:$core" "souther.plugin.version:$plugin" "raoh.version:$raoh" \
            "spring-boot.version:$boot"; do
  if [ -z "${pair#*:}" ]; then
    echo "could not read <${pair%%:*}> from pom.xml" >&2
    exit 2
  fi
done

failed=""
check() { # <label> <found> <expected> <which>
  if [ "$2" != "$3" ]; then
    echo "version drift: $1 = '$2' ($4 is '$3')" >&2
    case " $failed " in *" $4 "*) ;; *) failed="$failed $4" ;; esac
  fi
}

runtime_dependency='<artifactId>\s*souther-runtime\s*</artifactId>\s*<version>\s*([^<\s]+)\s*</version>'

check "account deps.edn souther-runtime" \
  "$(first account/deps.edn 'souther-runtime\s+\{:mvn/version\s+"([^"]*)"')" "$core" souther.version
check "account deps.edn souther-compiler" \
  "$(first account/deps.edn 'souther-compiler\s+\{:mvn/version\s+"([^"]*)"')" "$core" souther.version
check "issuetracker build.gradle.kts southerVersion" \
  "$(first issuetracker/build.gradle.kts '\n\s*southerVersion\s*=\s*"([^"]*)"')" "$core" souther.version
check "README souther-runtime snippet version" \
  "$(first README.md "$runtime_dependency")" "$core" souther.version
check "README souther-gradle-plugin snippet southerVersion" \
  "$(first README.md '\n\s*southerVersion\s*=\s*"([^"]*)"')" "$core" souther.version

check "issuetracker build.gradle.kts plugin id" \
  "$(first issuetracker/build.gradle.kts 'id\("org\.souther-lang\.souther"\)\s+version\s+"([^"]*)"')" \
  "$plugin" souther.plugin.version
check "README souther-maven-plugin snippet version" \
  "$(first README.md '<artifactId>\s*souther-maven-plugin\s*</artifactId>\s*<version>\s*([^<\s]+)\s*</version>')" \
  "$plugin" souther.plugin.version
check "README souther-gradle-plugin snippet version" \
  "$(first README.md 'id\("org\.souther-lang\.souther"\)\s+version\s+"([^"]*)"')" \
  "$plugin" souther.plugin.version

check "account deps.edn raoh" \
  "$(first account/deps.edn 'net\.unit8\.raoh/raoh\s+\{:mvn/version\s+"([^"]*)"')" "$raoh" raoh.version
check "issuetracker build.gradle.kts raohVersion" \
  "$(first issuetracker/build.gradle.kts 'val\s+raohVersion\s*=\s*"([^"]*)"')" "$raoh" raoh.version

check "issuetracker build.gradle.kts Spring Boot plugin" \
  "$(first issuetracker/build.gradle.kts 'id\("org\.springframework\.boot"\)\s+version\s+"([^"]*)"')" \
  "$boot" spring-boot.version

for which in $failed; do
  case "$which" in
    souther.version)
      echo "Souther version is inconsistent. Reconcile with: bin/set-version.sh $core" >&2 ;;
    souther.plugin.version)
      echo "Build-plugin version is inconsistent. <souther.plugin.version> in pom.xml is the authority;" >&2
      echo "the files that have to match it are issuetracker/build.gradle.kts and the README snippets." >&2
      echo "There is no set-version.sh for it: a plugin release is not a Souther release, and the two" >&2
      echo "move on their own schedules." >&2 ;;
    raoh.version)
      echo "Raoh version is inconsistent. <raoh.version> in pom.xml is the authority; the files that" >&2
      echo "have to match it are account/deps.edn and issuetracker/build.gradle.kts. There is no" >&2
      echo "set-version.sh for Raoh: a Raoh bump is not a Souther bump, and two files edited by hand is" >&2
      echo "less to keep right than a second script." >&2 ;;
    spring-boot.version)
      echo "Spring Boot version is inconsistent. <spring-boot.version> in pom.xml is the authority, and" >&2
      echo "dependabot moves it; issuetracker/build.gradle.kts, which dependabot does not read, has to" >&2
      echo "follow it by hand." >&2 ;;
  esac
done
[ -z "$failed" ] || exit 1

echo "Souther version consistent everywhere: $core"
echo "Build-plugin version consistent everywhere: $plugin"
echo "Raoh version consistent everywhere: $raoh"
echo "Spring Boot version consistent everywhere: $boot"
