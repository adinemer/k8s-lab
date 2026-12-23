# Upgrade runbook: kubeadm cluster (k8s-lab)

Draft 14 Dec 2026 (P1-01). Sources: Version Skew Policy, Upgrading kubeadm clusters, Changing the Kubernetes package repository, Deprecated API Migration Guide. First used in P1-02 (17-20 Dec 2026, 1.35.10 to 1.36.8), then in P1-03 (22-23 Dec 2026, 1.36.8 to 1.37.4), and corrected from what happened each time. The 1.36/1.37 values in sections 3-5 are from P1-03; update them for the next run.

Conventions:
- Commands marked **[ThinkPad]** run in `~/Projects/k8s-lab` on the host. Commands marked **[node]** run on the node after `ssh <node>` (cp1, cp2, cp3, w1, w2, w3).
- `V` is the target patch version. Set it once per upgrade in step 4.1 and use it everywhere below.

## 1. Scope

- Cluster: k8s-lab, 3 control planes (cp1, cp2, cp3; stacked etcd; kube-vip VIP 192.168.150.10 = api.lab.internal) and 3 workers (w1, w2, w3). Cilium CNI, kube-proxy present.
- Current version: 1.37.4 (since 23 Dec 2026; 1.36.8 before P1-03, 1.35.10 before P1-02).
- Path: 1.35 → 1.36 (P1-02, upgrade done 20 Dec 2026), then 1.36 → 1.37 (P1-03, done 23 Dec 2026). Each run goes to the latest patch of the target minor, read from the package list in step 4.1, not from memory.
- One minor per run. Why:
  - kubeadm supports only a one-minor jump.
  - In HA, the API servers may differ by at most one minor while the upgrade is in progress, and the controller-manager and scheduler may be at most one minor older than the API server.
  - Deprecated APIs are removed across releases, and objects must be migrated release by release.

## 2. Version skew rules

| Component | Allowed difference from the API server | Direction |
|---|---|---|
| kube-apiserver (HA) | newest and oldest instance at most 1 minor apart | — |
| kube-controller-manager, kube-scheduler | up to 1 minor | older only, never newer |
| kubelet | up to 3 minors | older only, never newer |
| kube-proxy | up to 3 minors | older only, never newer |
| kubectl | 1 minor | older or newer |

Consequences:
- Control planes go first. A kubelet may lag the API server but must never be ahead of it.
- All three control planes must be on 1.36 before any of them goes to 1.37.
- ThinkPad kubectl must be within one minor of the API server before, during and after the run. v1.36 is inside the skew for a 1.35, 1.36 or 1.37 cluster. P1-02 ran with v1.35.12, which is too old for 1.37, so check it in pre-flight step 1.

## 3. Pre-flight

Do all of this before touching a node. Stop if any check fails.

1. **Cluster healthy** [ThinkPad]. The upgrade assumes a healthy starting point. kubeadm refuses if any node isn't Ready.
   ```
   ./lab-start.sh
   kubectl version                      # client within 1 minor of the current and the target server version
   kubectl get nodes -o wide            # 6 Ready, all v1.36.8
   kubectl get --raw='/readyz?verbose'  # every check ok, through the VIP
   kubectl -n drill get deploy web      # 3/3
   ```
2. **etcd members healthy** [ThinkPad]. All 3 must be healthy, because each control-plane upgrade restarts one member.
   ```
   kubectl -n kube-system exec etcd-cp1 -- etcdctl \
     --endpoints=https://127.0.0.1:2379 \
     --cacert=/etc/kubernetes/pki/etcd/ca.crt \
     --cert=/etc/kubernetes/pki/etcd/server.crt \
     --key=/etc/kubernetes/pki/etcd/server.key \
     endpoint health --cluster
   ```
3. **Removed-API scan** [ThinkPad]. Helm releases (Cilium, kube-prometheus-stack, metrics-server) and the repo manifests can use APIs the target removes. Anything flagged as removed in the target is fixed before the upgrade.
   ```
   pluto detect-files -d ~/Projects/k8s-lab -owide --target-versions k8s=v1.37.0
   pluto detect-helm -owide --target-versions k8s=v1.37.0
   pluto detect-api-resources -owide --target-versions k8s=v1.37.0
   ```
   `kubeadm upgrade plan` does not check workload manifests, so this scan is the only check that finds an old API in the repo.
   Then look for budgets that will block a drain. `ALLOWED DISRUPTIONS` 0 while the app is healthy means its node will not drain:
   ```
   kubectl get pdb -A
   ```
4. **Release notes**. Read the target minor's "Deprecations and removals" and "Urgent upgrade notes". For each change, decide whether it affects this cluster or its upgrade, and what you would check. Note the decisions in the P1-02/P1-03 Keep write-up.
5. **Container runtime and cgroups** [node, all 6]. The target's kubelet needs a supported containerd, and the kubelet runs on cgroup v2 only (FailCgroupV1 defaults to true).
   ```
   containerd --version
   stat -fc %T /sys/fs/cgroup           # must print cgroup2fs
   ```
   Compare the containerd version with the target release's container runtime requirements.
6. **Cilium compatibility** [ThinkPad]. Cilium isn't upgraded by kubeadm.
   ```
   helm -n kube-system list
   ```
   Check the Cilium chart version against Cilium's Kubernetes compatibility table for the target minor. If it isn't supported, upgrade Cilium first, following Cilium's own upgrade guide. Checked 22 Dec 2026: no stable Cilium lists 1.37 (1.20.6 stops at 1.36), and unlisted means untested, not incompatible. Decision for P1-03: read the 1.37 changelog for CNI changes, found none that matter here, stay on 1.20.4 with pre-P1-03 as the way back. After the run: all Cilium pods Running, and the agent on cp1 reported OK.
7. **Certificates** [cp1]. kubeadm renews its managed certificates during the upgrade by default. Pre-flight is only checking expiry: nothing must expire during the window, and the CA has years left.
   ```
   sudo kubeadm certs check-expiration
   ```
8. **Backups** [ThinkPad]. etcd snapshot (the recovery path if etcd breaks), then VM snapshots of all 6 nodes (the whole-lab undo).
   ```
   ./etcd-backup.sh                     # runs on the host, saves to backups/
   ./snapshot-all.sh pre-P1-03          # name it after the current unit
   ```
9. **Traffic** [ThinkPad, second terminal]. Start `./traffic.sh` and leave it running. It measures whether the app noticed the upgrade.

## 4. Order

Why this order: API server first, because everything else may lag it but never lead it. One node at a time, so etcd keeps quorum (2 of 3) and the VIP always has a live API server behind it. Workers last and one at a time, so the web PodDisruptionBudget (PDB) is never violated.

### 4.1 Switch the package repository (every node, before its upgrade)

pkgs.k8s.io has one repository per minor, so the 1.37 packages are invisible until the repo URL changes. [node]
```
cat /etc/apt/sources.list.d/kubernetes.list
sudo sed -i 's#/v1.36/#/v1.37/#' /etc/apt/sources.list.d/kubernetes.list
sudo apt update
apt-cache madison kubeadm             # cp1: pick the newest 1.37 patch; other nodes: the same patch as cp1
V=1.37.Z                              # replace Z with that patch number
```
`V` lives only in the current shell. Set it again on each node.

### 4.2 First control plane: cp1

1. **kubeadm** [cp1]. kubeadm must be at the target before it can upgrade anything else.
   ```
   sudo apt-mark unhold kubeadm && sudo apt-get install -y kubeadm="${V}-*" && sudo apt-mark hold kubeadm
   kubeadm version
   ```
2. **Plan** [cp1]. Checks that the cluster can be upgraded, shows target versions and component-config changes. Read it, don't skim it.
   ```
   sudo kubeadm upgrade plan
   ```
3. **Apply** [cp1]. This is the only `apply` in the whole run. It checks health and skew, pulls images, upgrades the static pods (API server, controller-manager, scheduler, etcd) one by one, rolls back a component that fails to start, renews certificates and writes backups to `/etc/kubernetes/tmp`. CoreDNS and kube-proxy are **not** upgraded yet: since v1.28, kubeadm waits until every control plane is upgraded.
   ```
   sudo kubeadm upgrade apply "v${V}"
   ```
   Success line: `[upgrade/successful] SUCCESS! Your cluster was upgraded to "v1.37.Z".`
4. **CNI** [ThinkPad]. Upgrade Cilium here only if pre-flight step 6 said it must. Cilium runs as a DaemonSet, so this is done once, not per node.
5. **Drain** [ThinkPad]. Moves non-DaemonSet pods away before the kubelet restarts. Control planes are tainted NoSchedule, so this is mostly a cordon. `--delete-emptydir-data` is needed if a monitoring pod on the node uses emptyDir.
   ```
   kubectl drain cp1 --ignore-daemonsets --delete-emptydir-data
   ```
6. **kubelet and kubectl** [cp1]. The kubelet must not be newer than the API server, and now it may catch up.
   ```
   sudo apt-mark unhold kubelet kubectl && sudo apt-get install -y kubelet="${V}-*" kubectl="${V}-*" && sudo apt-mark hold kubelet kubectl
   sudo systemctl daemon-reload
   sudo systemctl restart kubelet
   ```
7. **Uncordon** [ThinkPad].
   ```
   kubectl uncordon cp1
   ```
8. **Verify the node** (section 5.1) before moving on.

### 4.3 Other control planes: cp2, then cp3

The same as cp1 (4.1, then 4.2 steps 1, 5, 6, 7, 8), with two differences:
- No `upgrade plan` and no CNI step.
- Run `upgrade node` instead of `upgrade apply`. It fetches the ClusterConfiguration from the cluster, renews certificates, upgrades this node's static pods and its kubelet configuration. On cp3 (the last control plane), it also upgrades CoreDNS and kube-proxy.
  ```
  sudo kubeadm upgrade node
  ```

Finish cp2 completely, including verification, before starting cp3. Starting both at once could take 2 of 3 etcd members down.

### 4.4 Workers: w1, then w2, then w3

One at a time. Wait for web to be 3/3 again before the next drain (section 7, PDB).

1. Repo switch (4.1) [node].
2. kubeadm [node]:
   ```
   sudo apt-mark unhold kubeadm && sudo apt-get install -y kubeadm="${V}-*" && sudo apt-mark hold kubeadm
   ```
3. Upgrade the kubelet configuration [node]. On a worker, `upgrade node` only fetches the ClusterConfiguration and updates the local kubelet config.
   ```
   sudo kubeadm upgrade node
   ```
4. Drain [ThinkPad]:
   ```
   kubectl drain w1 --ignore-daemonsets --delete-emptydir-data
   ```
   If the worker holds two web pods, the second eviction is refused with "Cannot evict pod as it would violate the pod's disruption budget" and retried every 5 seconds until the replacement pod is Ready. This is normal: on w3 it was refused three times, then accepted.
5. kubelet and kubectl [node]: the same commands as 4.2 step 6.
6. Uncordon [ThinkPad]:
   ```
   kubectl uncordon w1
   ```
7. Verify the node (5.1), then `kubectl -n drill get deploy web` shows 3/3 before the next worker.

## 5. Verify

### 5.1 After each node [ThinkPad]

```
kubectl get nodes -o wide                 # this node Ready, VERSION v1.37.Z
kubectl get --raw='/readyz?verbose'       # all ok through the VIP
kubectl -n kube-system get pods -o wide --field-selector spec.nodeName=cp1
```
- Control plane node: kube-apiserver, kube-controller-manager, kube-scheduler, etcd and kube-vip pods Running on it with no restart loop. The etcd health check from pre-flight step 2 shows 3 healthy members.
- Right after the kubelet step, etcd and the API server on that node show 1-2 restarts, and the API server can be 0/1 for a short while. Wait until it is 1/1 and the counts have stopped rising before the next node:
  ```
  kubectl -n kube-system wait --for=condition=Ready pod/kube-apiserver-cp1 --timeout=180s
  ```
- Any node: Cilium agent on it Running and Ready.

### 5.2 After the whole run [ThinkPad]

```
kubectl get nodes -o wide                       # 6 Ready, all v1.37.Z
kubectl version                                 # server v1.37.Z
kubectl -n kube-system get ds kube-proxy -o wide
kubectl -n kube-system get deploy coredns -o wide
kubectl -n drill get deploy web                 # 3/3
```
- kube-proxy and CoreDNS images show the new versions (upgraded after cp3).
- `traffic.sh`: zero failed requests, or each failure explained (P1-02's exit condition).
- etcd health check: 3 healthy.
- Then clean up. Delete the backups kubeadm leaves on the control planes, then take the snapshot:
  ```
  for n in cp1 cp2 cp3; do
    ssh "$n" "sudo find /etc/kubernetes/tmp -mindepth 1 -maxdepth 1 -name 'kubeadm-backup-*' -exec rm -rf {} +"
  done
  ./snapshot-all.sh clean
  ```

## 6. Failure and recovery

| Stage | What you'd see | Recovery |
|---|---|---|
| Repo switch | `madison` shows no 1.37 versions | Wrong URL in kubernetes.list; check the file against "Changing the Kubernetes package repository" |
| `upgrade plan` / `apply` pre-checks | Refuses: node not Ready, unhealthy control plane, skew violation | Fix the reported condition first; nothing has changed yet |
| `upgrade apply` / `upgrade node` | A component fails to start | kubeadm rolls it back by itself. If it stopped without rolling back (crash, shutdown), run the same command again: it is idempotent. `sudo kubeadm upgrade apply --force` re-runs it without changing the version |
| Rollback itself failed | Static pod missing or broken; etcd won't start | Restore manifests from `/etc/kubernetes/tmp/kubeadm-backup-manifests-<date>-<time>` into `/etc/kubernetes/manifests`; etcd data from `kubeadm-backup-etcd-<date>-<time>` into `/var/lib/etcd` |
| Drain | Hangs on "Cannot evict pod as it would violate the pod's disruption budget" | Another node is still draining or web isn't 3/3. Wait for the replacement pod to be Ready; never force past a PDB |
| Drain | The same message for one pod, and it never clears | Its PDB allows 0 disruptions (`kubectl get pdb -A`), for example 1 replica with minAvailable 1. Ctrl-C (the node stays cordoned), raise replicas and keep minAvailable below them, wait for ALLOWED DISRUPTIONS 1, drain again. Seen in P1-03 with drill/trap-ledger.yaml on w3. 2 replicas with minAvailable 2 would still block |
| Drain | Refuses: pod with local storage (emptyDir) | Add `--delete-emptydir-data` |
| kubelet restart | Node NotReady; `journalctl -xeu kubelet` errors | Read the journal: cgroup v1, config, or a runtime problem. Check `systemctl status kubelet` |
| CoreDNS or kube-proxy | Still old after cp3 | `upgrade node` on cp3 didn't finish; run it again on cp3 |
| Anything you can't reason about | — | Stop. `WAIT_SECONDS=900 ./revert-all.sh pre-P1-02` returns the whole lab to before the upgrade. Remember: VM clocks restart from the snapshot time after a revert, so event ages are unreliable |

## 7. Lab notes

- **kube-vip** is a static pod in `/etc/kubernetes/manifests` on cp1–cp3, but it isn't a kubeadm component: the upgrade doesn't change it. Check on cp1 which kubeconfig its manifest mounts (admin.conf or super-admin.conf), and that kube-vip is Running on each control plane after its upgrade.
- **VIP holder**: before starting, note which node holds the VIP, and expect about 15-20 seconds of API timeouts through the VIP while that node is upgraded. Seen in P1-02: timeouts on cp1 and cp3, each holding the VIP at the time, and none on cp2, which wasn't. The VIP moved to another control plane both times. Seen again in P1-03: about 20 seconds on cp3, the holder (VIP moved to cp1), at the kubelet step, when kube-vip restarted. Two single failed checks in P1-03 (14:23:18 and 14:53:07) came without a VIP move; cause not established, and an etcd leader change was ruled out for the first. Why the move takes about 20 seconds is not established.
  ```
  kubectl -n kube-system get lease plndr-cp-lock -o jsonpath='{.spec.holderIdentity}'
  ```
- **App traffic during the run**: traffic.sh had 0 failed requests in P1-02 and in P1-03 (0 of 29550), including while w1, the node it targets, was drained. kube-proxy is a DaemonSet pod, so it stays on a drained node and forwards NodePort traffic to web pods on other workers.
- **web PDB** (minAvailable 2, 3 replicas, workers only): a drain evicts the worker's web pods one at a time, each waiting until the previous replacement is Ready. Draining a second worker before then would block on the PDB. Hence one worker at a time, with web 3/3 between drains.
- **Snapshots**: `pre-P1-02` / `pre-P1-03` before the first node; `clean` after verification. Take the etcd backup too: a VM revert undoes everything, while an etcd restore recovers the cluster state on its own.
- **Lab scripts**: lab-start.sh and lab-shutdown.sh don't depend on the Kubernetes version. node-prep.sh (K8S_MINOR), kubeadm-config.yaml (kubernetesVersion) and lab.yaml (kubernetes) all pin the current minor (1.37 since P1-03), so update all three to the new minor after each run, or a rebuilt node (P1-08) comes up at the old version.
- **ThinkPad kubectl**: upgraded from v1.35.12 to v1.36.8 on 20 Dec 2026, which is within one minor of 1.37. Upgrade it before a 1.38 run.
