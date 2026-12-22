# Developer guide

You can contribute to Tyger without Azure access. GitHub Actions checks pull
requests. Today, maintainers test changes that could break a cloud
installation in a separate Azure environment before merge; automatic cloud
tests for pull requests are planned.

## How changes are tested

### Today

- **On every pull request,** GitHub Actions runs the unit tests, formatting and
  code-scanning checks, the binary builds, and an end-to-end test against a
  local Docker installation of Tyger. None of these use Azure credentials.

On pushes to `main`, the GitHub Actions workflow also defines jobs that build
images, deploy to the shared Azure test environments and run cloud tests. A
passing pull request does not show that the change works in Azure. Maintainers
test changes to installation, access or networking before merge.

### Planned

The draft pipelines in `build/` describe the following cloud checks. They are not a substitute for the maintainer test procedure today.

- **Pull requests:** The plan is to start cloud tests automatically for branches in this repository. Each run builds its own images. The PR number selects one of 15 reusable pairs of Azure environments, one public-network and one private-network. Builds can overlap. With the slot lock configured, only one deployment-and-test stage uses a pair at a time.
- **Coverage:** The public environment runs owner and contributor tests. A separate operator job checks that Tyger refuses login because the operator has no Tyger role. It then tests server logs and database migrations using Azure credentials. In the private environment, the pipeline runs a basic test and checks that an outside agent cannot read the API metadata or the same signed storage blob that was readable inside. The legacy-organization suite is optional. The draft does not include the existing Windows certificate sign-in test.
- **GPU tests:** Both pipelines leave the GPU node pool minimum at zero and skip `TestGpuResourceRequirement` and `TestTargetGpuNodePool` by default. When the cluster's region has enough quota for a GPU node, set `runGpuTests` to `true` to raise the minimum to one and include both tests.
- **Forks:** The intended policy is for a maintainer to review the exact revision before requesting a cloud run. Whether a comment can start that run depends on the project's Azure DevOps settings. If the required controls are unavailable, use the manual procedure below.
- **After merge:** The main pipeline uses the same test definitions against the shared `main` environments. Its automatic trigger is disabled until the existing GitHub Actions deployments are retired.
- **Cleanup:** Every six hours, the proposed cleanup pipeline checks each slot. Closing one PR does not release the pair if another open PR maps to it.

## If you're contributing from outside the team

You do not need Azure or access to the maintainers' pipeline. In the
repository's dev container, run `make -s restore` and then `make -s unit-test`.
For the local end-to-end tests, run `make open-docker-window`. In a **new
terminal in that window**, run `test "$TYGER_ENVIRONMENT_TYPE" = docker && make -s -j 4`.
GitHub Actions runs additional checks, including code scanning and binary
builds.

If your change needs testing in Azure, a maintainer does that after reviewing
it, with the procedure below. Say in the pull request which areas it touches.

## Testing a pull request in Azure by hand

This section is for maintainers with access to Tyger's development Azure
subscription. It is how pull requests are tested in Azure today. Once the
planned pull request tests run, it remains the fallback for when they can't.

### When it's required

Until the automatic pull request tests run, test a pull request in Azure
before approving it when it changes any of these:

- **Installation:** the `tyger cloud` and `tyger api` install and uninstall
  code, the configuration templates under `deploy/config`, or the scripts and
  Makefile targets used to deploy.
- **The Helm chart** under `deploy/helm`.
- **Identity and access control:** how clients or services sign in, role
  assignments, managed identities or federated credentials.
- **Networking:** private links, DNS, firewalls or TLS.

Other changes are covered by the pull request's checks. When in doubt, test.

### Before you start

- **Review the code first.** You'll run the pull request's code with your own
  Azure permissions, so read every changed file, including scripts, Makefiles,
  Dockerfiles and workflows. This matters most for pull requests from forks.
- **Use your own environment.** `tygerci` and `tygercipriv` are reserved for
  testing `main`, and names starting with `tyger-gpr` for the planned pull
  request tests. Never deploy a pull request to any of them: another run
  could then test the wrong code.
- **Use time-limited access where available.** You need permission to deploy
  resources and role assignments in the development subscription, push to the
  development image registry, and act as a Tyger owner in your environment.
  The full suite also needs access to server logs and permission to create and
  drop a test database. If you lack any of these, have an authorized maintainer
  run the affected tests.
- **Private networking:** test in a private-network environment
  (`TYGER_USE_PRIVATE_LINK=true`) only when the change affects private
  networking. You'll need a machine inside that network.

### Steps

Use a fresh Bash terminal in the dev container's cloud window, on a machine
reserved for this test. Stop at the first failed command. Review the exact
commit printed below before signing in to Azure.

Start a separate shell for the test with `bash --norc`. A failed check then
ends only that shell, and the test's settings don't affect your other
terminals. If it ends early, delete the test directory it printed.

1. **Start from a clean copy of the pull request,** so nothing from other work
   (local changes, build output, earlier sign-ins) affects the test. Record the
   commit you test.

   ```bash
   set -euo pipefail
   read -rp 'Pull request number: ' pr
   [[ "$pr" =~ ^[1-9][0-9]*$ ]] || exit 1
   TYGER_TEST_DIR="$(mktemp -d)"
   export TYGER_TEST_DIR
   echo "Test directory: $TYGER_TEST_DIR"
   git clone https://github.com/microsoft/tyger.git "$TYGER_TEST_DIR/src"
   cd "$TYGER_TEST_DIR/src"
   git fetch origin "refs/pull/$pr/head"
   git switch --detach FETCH_HEAD
   git rev-parse HEAD
   ```

2. **Keep the test's credentials and installed binaries in its temporary
   directory:**

   ```bash
   export HOME="$TYGER_TEST_DIR/home"
   export AZURE_CONFIG_DIR="$HOME/.azure" DOCKER_CONFIG="$HOME/.docker"
   export KUBECONFIG="$HOME/.kube/config" TYGER_CACHE_FILE="$HOME/tyger-cache.yaml"
   export GOBIN="$HOME/bin"
   mkdir -p "$AZURE_CONFIG_DIR" "$DOCKER_CONFIG" "$HOME/.kube" "$GOBIN"
   export PATH="$GOBIN:$PATH"
   ```

3. **Enter the name of your own environment.** At Azure sign-in, select the
   development subscription you are authorized to use. Check the rendered
   configuration against that selection, not the other way around.

   ```bash
   read -rp 'Your personal Tyger environment name: ' TYGER_ENVIRONMENT_NAME
   [[ "$TYGER_ENVIRONMENT_NAME" =~ ^[a-z][a-z0-9-]{2,23}$ ]] || exit 1
   case "${TYGER_ENVIRONMENT_NAME//-/}" in
     tygerci|tygercipriv|tygergpr*) echo 'Reserved CI name; stopping.' >&2; exit 1 ;;
   esac
   export TYGER_ENVIRONMENT_NAME TYGER_ENVIRONMENT_TYPE=cloud TYGER_AUTH_METHOD=az TYGER_ORG=lamna
   az login
   subscription="$(az account show --query id -o tsv)"
   scripts/get-config.sh -o json | jq -e --arg env "$TYGER_ENVIRONMENT_NAME" --arg sub "$subscription" \
     '.kind == "azureCloud" and .environmentName == $env and
      .cloud.resourceGroup == $env and .cloud.subscriptionId == $sub'
   ```

4. **Build the pull request's images under their own tag and deploy them,**
   then check you're signed in to your own environment, as an owner, before
   running any tests:

   ```bash
   tag="pr-${pr}-$(git rev-parse --short=12 HEAD)-$(basename "$TYGER_TEST_DIR")"
   make -s docker-build EXPLICIT_IMAGE_TAG="$tag" DO_NOT_BUILD_IMAGES=false DOCKER_BUILD_PUSH_FLAGS=--push
   export EXPLICIT_IMAGE_TAG="${tag}-amd64" DO_NOT_BUILD_IMAGES=true
   make -s up INSTALL_CLOUD=true
   make -s migrate
   expected_url="$(make -s get-tyger-url)"
   tyger login status --format json | jq -e --arg url "$expected_url" \
     '(.serverUrl | rtrimstr("/")) == ($url | rtrimstr("/")) and
      ((.roles // []) | index("owner") != null)'
   ```

   The first deployment creates the environment's Azure resources and takes
   longer. Stop if the server or owner-role check fails.

5. **Run the tests:**

   ```bash
   make -s integration-test-no-up INTEGRATION_TEST_FLAGS="-assert-role owner"
   ```

   For a quicker pass, `make -s integration-test-no-up-fast-only` skips the
   slow tests. The contributor-role and legacy-organization suites aren't part
   of this procedure.

6. **Record the result on the pull request:** a comment with the commit you
   tested, the commands you ran and the outcome. Report the commit, test names
   and outcome; do not paste sign-in output, internal endpoints or raw cloud
   logs into the public pull request. If later commits change the same areas,
   test again.

### Cleanup

- **Scale down.** The CPU and GPU node pools scale to zero when idle unless
  you raised their minimums. Unset `TYGER_MIN_NODE_COUNT`,
  `TYGER_MIN_CPU_NODE_COUNT` and `TYGER_MIN_GPU_NODE_COUNT` before running
  `make -s ensure-environment`.
- **Remove the environment if you won't use it for a while.**
  Recheck the subscription and resource group from step 3 before removal.
  `make -s remove-environment` deletes the environment's Azure resources. To
  remove only the Tyger API and keep the cluster, use `make -s down`.
- **Remove this test's sign-ins and the copy of the code,** then leave the
  test shell with `exit`. Go stores its module cache read-only, so make the
  directory writable before deleting it:

  ```bash
  az logout
  cd /
  chmod -R u+w -- "${TYGER_TEST_DIR:?}"
  rm -rf -- "${TYGER_TEST_DIR:?}"
  ```
