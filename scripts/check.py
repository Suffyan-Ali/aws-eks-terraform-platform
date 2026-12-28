"""Check contracts across rendered Kubernetes resources, Terraform and docs."""
from pathlib import Path
import hashlib
import re
import subprocess
import xml.etree.ElementTree as ET

import yaml


def require(condition, message):
    if not condition:
        raise SystemExit("FAIL: " + message)


def chart():
    rendered = subprocess.check_output(
        ["helm", "template", "probe", "demo", "--namespace", "eks-lab-demo"],
        text=True,
    )
    docs = {x["kind"]: x for x in yaml.safe_load_all(rendered) if x}
    dep = docs["Deployment"]["spec"]
    pod = dep["template"]["spec"]
    svc = docs["Service"]["spec"]
    hpa = docs["HorizontalPodAutoscaler"]["spec"]
    pdb = docs["PodDisruptionBudget"]["spec"]
    container = pod["containers"][0]
    labels = dep["template"]["metadata"]["labels"]
    require(svc["selector"] == labels == dep["selector"]["matchLabels"]
            == pdb["selector"]["matchLabels"], "service, PDB and deployment labels")
    require(svc["type"] == "NodePort" and svc["ports"][0]["targetPort"]
            == container["ports"][0]["name"], "named port routing")
    tf = Path("load-balancer.tf").read_text()
    port = int(re.search(r"node_port\s*=\s*(\d+)", tf)[1])
    conf = docs["ConfigMap"]["data"]["default.conf"]
    require(port == svc["ports"][0]["nodePort"] and
            f'listen {container["ports"][0]["containerPort"]};' in conf, "TCP port chain")
    path = container["readinessProbe"]["httpGet"]["path"]
    require(f'location = {path} ' in conf and
            re.search(r'path\s*=\s*"' + re.escape(path) + '"', tf), "health check path")
    digest = hashlib.sha256(Path("demo/default.conf").read_bytes()).hexdigest()
    require(dep["template"]["metadata"]["annotations"]["checksum/config"] == digest,
            "ConfigMap checksum must trigger a rollout")
    require(hpa["scaleTargetRef"]["name"] == docs["Deployment"]["metadata"]["name"]
            and "replicas" not in dep and hpa["minReplicas"] >= 2
            and hpa["maxReplicas"] >= hpa["minReplicas"]
            and "cpu" in container["resources"]["requests"], "HPA ownership and limits")
    require(not pod["automountServiceAccountToken"] and pod["securityContext"]["runAsNonRoot"]
            and not container["securityContext"]["allowPrivilegeEscalation"]
            and container["securityContext"]["readOnlyRootFilesystem"]
            and "@sha256:" in container["image"], "workload hardening")
    print("PASS: Helm workload, routing, health checks, HPA and security")


def docs():
    for doc in [Path("README.md"), *Path("docs").glob("*.md")]:
        for target in re.findall(r"\]\(([^)]+)\)", doc.read_text()):
            if not target.startswith(("https://", "#")):
                require((doc.parent / target.split("#")[0]).exists(), f"{doc}: {target}")
    for name in ("architecture", "traffic"):
        ET.parse(f"docs/{name}.svg")
    print("PASS: local Markdown targets and both SVG diagrams")


if __name__ == "__main__":
    chart()
    docs()
