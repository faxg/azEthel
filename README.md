# azEthel

azEthel is a standalone AKS demonstrator for EthelApp and EthelFlow.
The [deployment plan](.azure/deployment-plan.md) and
[ETHEL alignment log](.azure/ethel-alignment.md) describe the target.
The CLI can check prerequisites and resolve refs now; Azure provisioning
and application deployment are **not implemented**.

## CLI setup

Install Python 3.11+. From the checkout root in Bash (Git Bash on Windows):

```bash
python -m venv .venv
python -m pip --python .venv install -r requirements.lock -e .
./azethel --help
./azethel doctor --check-refs
./azethel refs --app-ref refs/heads/sd/demonstrator --flow-ref refs/heads/sd/demonstrator
```

The root launcher uses the checkout's `.venv`; no activation or PATH changes
are needed. `doctor` checks local tools and files and exits nonzero when
blocked. It does not authenticate, register features, or write to Azure.
`refs` verifies independently selected branches, tags or full commit SHAs in
temporary Git repositories and checks for required build/bootstrap files.
Omitted refs use the pinned demonstrator tags and verify their expected
commits. This verifies source layout, not runtime compatibility.

`bin/azethel` is the old scaffold, not the supported entry point.

