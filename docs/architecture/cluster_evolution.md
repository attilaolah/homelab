# Cluster evolution

Related: [IPv6 networking](ipv6_networking.md), [Rollout conventions](../operations/rollout_conventions.md), [Tasks](../operations/tasks.md), [Index](../index.md).

The cluster started out as a hybrid Talos/Alpine Kubernetes setup, and was rebuilt from scratch on Clan, NixOS and Systemd to better utilise machines with wildly different specs.

## Talos and Kubernetes

The cluster started out with Talos nodes, managed by Flux.
Back in the early days, all software was running inside containers, managed by Kubernetes.

Over time, more and more machines were too low-spec to even start the Talos kernel.
Even some of the ones that did start had less than 4G disk space, which is the minimum recommended by Talos.
To work around that, Alpine was installed on the low-end machines, running nothing but K0s, so those too could join the cluster as worker nodes.

That did function, however as the cluster grew, it became obvious that the containerisation overhead was eating up almost all of the capacity.
After running the standard tools (Cilium, Node Exporter, log collection, kubelet itself) the nodes were essentially busy doing nothing.
This was a shame since these tiny machines, while not suitable for running heavier workloads, would be excellent to host small appliances like Caddy and etcd, and could increase redundancy by providing additional jumphosts or extra nodes for quorum.

## Rebuild on Clan, NixOS and Systemd

As a result, the cluster was rebuilt from scratch using Clan.
There is no containerisation overhead, and all binaries are installed into the host's Nix store and compiled against shared libraries, resulting in much lower disk, CPU and memory footprints.

Process isolation is provided by Systemd using standard namespaces.
Bubblewrap is used for additional protection against less-trusted code.
Podman can still provide a container wrapper if necessary.

High availability is achieved by tools such as Keepalived.
This is a lot more manual and quite rudimentary compared to full Kubernetes scheduling.
In practice however, the cluster shape was so asymmetric that most workloads had to be pinned to a few nodes as candidates anyway.
In the end, uptime is what matters.
