An AI agent can now change through the MCP what used to need the Tune page, biocollect, ecodata, pdfgen and the dashboard can run on docker-compose, and a deploy that is still running is no longer shown as a failed one.

## One port

The toolkit now uses a single port, 2010: the interface, the API and the deploy terminals, which the backend passes to ttyd inside the container. `docker-compose.yml` publishes it on 127.0.0.1 only and no longer publishes 2011-2100.

If you reach a toolkit on another machine, update its `docker-compose.yml` and either open an ssh tunnel (`ssh -L 2010:localhost:2010 that-machine`, then http://localhost:2010) or put a proxy with TLS and a login in front of port 2010. `apache-vhost-sample.conf` shows the whole proxy configuration, now one `ProxyPass` and one websocket rule instead of one block per terminal, and the new `nginx-vhost-sample.conf` does the same for nginx. Behind a proxy, set `TOOLKIT_PUBLIC_URL` (and `TOOLKIT_HTTPS`): the API and its live updates only accept the toolkit's own address, localhost:2010 and any you list in `TOOLKIT_EXTRA_ORIGINS`.

## Deploys

- **A running deploy is not a failed one.** Closing the Ansible console while its deploy was still running opened a results page saying "The command didn't finished correctly" over a chart of zeros, and stored the run as aborted even when it finished well later. Closing a live console now asks: abort the run and see how far it got, or leave it running and come back later.
- **The history says what happened.** A verdict is stored only once there is one, and a run that was labelled wrong before is corrected the next time it is opened. A run with no play recap (cancelled, killed or still going) says which of those it is and points at the log, instead of drawing an empty summary.
- **alerts 5.2.5 and later get Java 17.** They were matched with Java 11 and failed with `UnsupportedClassVersionError`.
- **Ubuntu 24.04** is no longer reported by the lint as under testing: it runs container hosts in production.

## MCP

- **`la_set_releases` takes `serviceVersions`**, the version of each service in use (the image tag on docker-compose), as the Tune page selectors do. It works on hubs too. Services that are not in use or not placed are refused.
- **`la_set_variables`** changes the variables the Tune page offers for a portal or a hub (a hub's `branding_source`, for one). Preview first, secrets hidden.
- **`la_set_extras`** reads and writes the Ansible Extras, the "Other variables" box of the Tune page: `docker_config_files`, `menu_config_json`, per-service overrides. It previews the change line by line, and a save turns on the Tune page's advanced switch, so the text is never invisible in the UI.
- **`la_create_project` takes `nameSuffix`**, for portals on a domain they share: `uk` gives `records-uk.l-a.site`, inside the domain's wildcard certificate and clear of the portals already there.
- **`la_deploy` answers with `stagingWarning`** when a run reaches production on a portal that has a staging host.
- **`la_list_runs` reads the whole run history**, not only the five newest runs, and an older run id can be looked up.
- **A hub save also stores its portal.** The portal keeps a copy of each hub's configuration, and a hub's inventory is generated from it: saving only the hub left a hub that had moved to docker with an inventory that still placed it on its VM. The portal is backed up first, as the hub is.

## docker-compose

- **biocollect, ecodata and pdfgen** can be placed on docker-compose hosts, with la-docker-compose 1.13.1 or later and generator-living-atlas 1.9.18 or later (it gives a portal that turns biocollect on its biocollect and ecodata OIDC clients). They default to the versions that have an image: biocollect 8.4, ecodata 5.9.2 and pdfgen 1.3. The lint asks for ecodata and pdfgen on the same compose server as biocollect, which reaches them inside that server, and keeps ecodata-reporting on a VM. Enabling events no longer enables ecodata-reporting.
- **The dashboard** can be placed on a docker-compose host, with la-docker-compose 1.15.0 or later. Only dashboard 2.3 and later have an image: the lint sends older versions to 2.6.
- **Data hubs.** A compose host that only carries a hub counts as a compose host: the docker leg of a deploy used to refuse it. A hub placed on its VM and on a compose host at the same time, to try it there, deploys from the compose host: its inventory used to stop parsing.
- **The Bootstrap 5 branding warning** (collectory after 6.2.2, logger after 4.5.0, alerts after 5.2.4) is no longer shown for a service that only runs on docker-compose hosts, with la-docker-compose 1.14.1 or later: it points each of those services at the Bootstrap 5 build of the branding by itself. The warning stays for a service that runs on a VM.

## generator-living-atlas 1.10.0

The image ships generator-living-atlas 1.10.0, which leaves behind the security advisories of simple-git, cross-spawn and brace-expansion. The inventories it writes do not change. The image used to install whatever release was the newest when its layer was built, and was still on 1.9.17; the release is now pinned, and the image build fails unless the image ships it and both it and the newest release write the inventories of a portal. 1.10.0 needs Node.js 22.18 or later, which the toolkit image has since 1.8.0. A toolkit 1.7.1 or older runs Node.js 20: there generator 1.10.0 stops and says so, and 1.9.18 is the last release to select.

## The image

The image is built on Ubuntu 24.04 (it was 22.04), with Python 3.12 under the Ansible that ala-install supports (ansible-core 2.17.3, which does not support the Python 3.14 of Ubuntu 26.04). Python 2 and the SSH server leave the image: nothing in it used them. Every build applies Ubuntu's security updates and fails if one is still pending, what the image downloads is checked against a fingerprint or a checksum, and the build also checks that Ansible plays with the image's configuration. The `ubuntu` user keeps its uid, so the volumes of an earlier image work as they are.

The backend's dependencies were updated: it no longer builds its assets with grunt (it serves `assets/` as it is), it talks to MongoDB with the 7 driver, and the libraries it does not use are gone. assh, the SSH wrapper every deploy goes through, is 2.17.4.

yo (8.1.0), forever and npm now come with the image, at pinned releases. They used to be installed in `/home/ubuntu/.npm-packages`, which `docker-compose.yml` keeps in a volume, so an installation kept the ones of the first image it ever ran, whatever the newer images had. The new image runs its own and leaves the volume as it is, so going back to an older image still works; the generator-living-atlas releases your projects selected stay there. The image has no Java any more: the CAS keys are generated by the backend itself, with the same format. The backend is installed from its lockfile with only what it runs with: its test and lint tools are no longer in the image.

Every build now scans the image for known vulnerabilities; a release is not published while it has one that can be fixed.

**No more root inside the toolkit.** The `ubuntu` user can no longer run `sudo` in the toolkit's terminals: it may only run, as root, the fix of the volumes' owner at start-up and `apt update`. Ansible still deploys as root on your servers, through ssh, as before; what changes is that the tasks it runs on the toolkit itself (reading the branding checkout, cloning it, asking GitHub for versions) now run as `ubuntu`. Until now the inventories' `ansible_become=yes` also reached the toolkit, so those tasks ran as root even when they said otherwise. The toolkit writes a `host_vars/localhost.yml` with `ansible_become: false` next to each project's inventories when it generates them and before each deploy. Files that earlier deploys left owned by root in `/data/la-toolkit/config` are given back to `ubuntu` when the toolkit starts. If you mount the Docker socket for the fast deploy, remember that it is still root on that host.

The fast deploy's `docker buildx` is built from the source of its v0.39.1 release with a fixed `go-archive`; the one in Docker's package has known vulnerabilities. The `tar` inside npm is 7.5.24, the newest that npm can use.

## Branding

The theme thumbnails are regenerated from base-branding, where each theme now has its own look. The `material` theme no longer exists there: it leaves the picker, and a project saved with it opens on `clean`, which is what base-branding builds it as.

## Documentation

- [Set up a Living Atlas portal with an AI agent](https://github.com/living-atlases/la-toolkit/blob/master/docs/agent-portal-setup.md): a prompt to paste into an agent, covering topology, the first deploy, moving services from VMs to containers, hubs, first data, backups and daily operation.
- [Connect an agent to the toolkit](https://github.com/living-atlases/la-toolkit/blob/master/docs/agent-mcp-setup.md): installing and registering the MCP server and the knowledge base.

Nothing to do when upgrading.
