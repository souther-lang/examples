#!/usr/bin/env bash
# Point every example at a Souther version. The version is declared in four places here: the
# souther.version property of the root pom, the Clojure account example's deps.edn, the Kotlin
# issuetracker example's build.gradle.kts, and the two snippets in the README that name it. A
# bump has to touch all of them; doing it by hand is
# how the rc3 bump first missed this build back when it lived inside the compiler repository.
# Run from anywhere:
#
#   bin/set-version.sh 0.1.0-SNAPSHOT
#
# Then verify with bin/check-version-consistency.sh (CI runs the same check).
set -euo pipefail

if [ $# -ne 1 ]; then
  echo "usage: bin/set-version.sh <version>" >&2
  exit 1
fi
version="$1"
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"

# 1. The Maven build: the version is a property, since the examples do not inherit from the compiler
#    reactor and cannot use ${project.version}.
mvn -q versions:set-property -Dproperty=souther.version -DnewVersion="$version" \
    -DgenerateBackupPoms=false -f pom.xml

# 2. Clojure account example (deps.edn, outside Maven): the runtime dep and the :gen compiler dep.
perl -pi -e "s{(org\.souther-lang/souther-(?:runtime|compiler)\s+\{:mvn/version\s+)\"[^\"]*\"}{\${1}\"$version\"}g" \
    account/deps.edn

# 3. Kotlin issuetracker example (build.gradle.kts, its own Gradle build outside Maven): what the
#    souther-gradle-plugin extension is told to compile with.
perl -pi -e "s{(^\s*southerVersion\s*=\s*)\"[^\"]*\"}{\${1}\"$version\"}" \
    issuetracker/build.gradle.kts

# 4. The README's two snippets that name the Souther a model compiles with: the souther-runtime a
#    Maven module declares, which the Maven plugin reads, and southerVersion = for Gradle. The
#    artifactId is part of the match, so no other dependency's <version> is moved. (${1} delimits
#    the backreference so a version starting with a digit is not read as $1<digit>.)
perl -0777 -pi -e "s{(<artifactId>\s*souther-runtime\s*</artifactId>\s*<version>\s*)[^<\s]*}{\${1}$version}g;
                   s{(\n\s*southerVersion\s*=\s*)\"[^\"]*\"}{\${1}\"$version\"}g" \
    README.md

# 5. Each substitution above succeeds whether or not it found what it rewrites, so what was written is
#    held by the same check CI runs: a place none of them reached is drift, and this ends with it.
"$root/bin/check-version-consistency.sh"
echo "Set Souther version to $version (pom, account, issuetracker, README)."
