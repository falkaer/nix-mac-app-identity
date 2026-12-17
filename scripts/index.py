# Builds the plan the activation follows from the closure of everything a
# system makes live: what to install and sign, and which launchd jobs depend on
# it, however indirectly, so they can be restarted when it changes.
#
# Usage: index.py <config.json>; writes the plan to stdout.
#
# Every app or program in the closure carries nix-support/app-identity.json, so
# using one anywhere is what registers it.

import json
import os
import sys


def read_graph(path, refs):
    # The format of exportReferencesGraph: for each path, the path, its
    # deriver, the number of references, then the references.
    with open(path) as f:
        lines = f.read().split("\n")
    i = 0
    while i < len(lines) and lines[i]:
        count = int(lines[i + 2])
        refs[lines[i]] = lines[i + 3:i + 3 + count]
        i += 3 + count


def store_path(path, store_dir):
    rest = os.path.realpath(path)[len(store_dir) + 1:]
    return store_dir + "/" + rest.split("/", 1)[0]


def closure(path, refs, cache):
    if path in cache:
        return cache[path]
    seen = set()
    pending = [path]
    while pending:
        p = pending.pop()
        if p in seen:
            continue
        seen.add(p)
        pending.extend(refs.get(p, []))
    cache[path] = seen
    return seen


def main():
    with open(sys.argv[1]) as f:
        config = json.load(f)
    store_dir = config["storeDir"]

    refs = {}
    for graph in config["graphs"]:
        read_graph(graph, refs)

    apps = {}
    programs = {}
    needs_of = {}
    for path in sorted(refs):
        marker = os.path.join(path, "nix-support", "app-identity.json")
        if not os.path.isfile(marker):
            continue
        with open(marker) as f:
            identity = json.load(f)
        if "app" in identity:
            # One package can be used in several places, each declaring its
            # own permissions: it is installed once and needs all of them.
            app = identity["app"]
            entry = apps.setdefault(app["dest"], {"manifest": app["manifest"], "dest": app["dest"], "permissions": set()})
            entry["permissions"].update(app.get("permissions", []))
            needs_of[path] = "app:" + app["dest"]
        elif "program" in identity:
            program = identity["program"]
            known = programs.get(program["name"])
            if known is not None and known["source"] != program["source"]:
                sys.exit(
                    "error: two programs are named %s, built from %s and %s;"
                    " they cannot share %s"
                    % (program["name"], known["source"], program["source"], program["path"])
                )
            entry = programs.setdefault(program["name"], dict(program, permissions=set()))
            entry["permissions"].update(program.get("permissions", []))
            needs_of[path] = "program:" + program["name"]

    cache = {}
    jobs = []

    def add_jobs(directory, domain_of, user):
        if not os.path.isdir(directory):
            return
        for entry in sorted(os.listdir(directory)):
            if not entry.endswith(".plist"):
                continue
            label = entry[: -len(".plist")]
            reachable = closure(store_path(os.path.join(directory, entry), store_dir), refs, cache)
            needs = sorted({needs_of[p] for p in reachable if p in needs_of})
            if needs:
                jobs.append({"label": label, "domain": domain_of(label), "user": user, "needs": needs})

    for job_dir in config["systemJobs"]:
        add_jobs(job_dir["dir"], lambda _, d=job_dir["domain"]: d, job_dir["user"])

    for home in config["homes"]:
        generation = home["generation"]

        def domain_of(label, generation=generation):
            domain_file = os.path.join(generation, "LaunchAgentDomains", label + ".domain")
            if os.path.isfile(domain_file):
                with open(domain_file) as f:
                    return f.read().strip()
            return "gui"

        add_jobs(os.path.join(generation, "LaunchAgents"), domain_of, home["user"])

    plan = dict(config["settings"])
    plan["apps"] = [dict(apps[dest], permissions=sorted(apps[dest]["permissions"])) for dest in sorted(apps)]
    plan["programs"] = [dict(programs[name], permissions=sorted(programs[name]["permissions"])) for name in sorted(programs)]
    plan["jobs"] = jobs
    json.dump(plan, sys.stdout, indent=2, sort_keys=True)


main()
