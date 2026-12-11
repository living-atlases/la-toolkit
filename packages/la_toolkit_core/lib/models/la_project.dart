import 'dart:collection';
import 'dart:convert';

import 'package:collection/collection.dart';
import 'package:copy_with_extension/copy_with_extension.dart';
import 'package:json_annotation/json_annotation.dart';
import 'package:latlong2/latlong.dart';
import 'package:objectid/objectid.dart';
import 'package:pub_semver/pub_semver.dart';
import 'package:tuple/tuple.dart';

import '../utils/foundation.dart';
import '../utils/map_utils.dart';
import '../utils/regexp.dart';
import '../utils/string_utils.dart';
import './cmd_history_entry.dart';
import './default_versions.dart';
import './deployment_type.dart';
import './host_services_checks.dart';
import './is_json_serializable.dart';
import './la_cluster.dart';
import './la_lat_lng.dart';
import './la_placement.dart';
import './la_project_status.dart';
import './la_releases.dart';
import './la_server.dart';
import './la_service_constants.dart';
import './la_service_deploy.dart';
import './la_service_deps_desc.dart';
import './la_service_desc.dart';
import './la_service_name.dart';
import './la_variable.dart';
import './la_variable_desc.dart';
import './prod_service_desc.dart';
import './version_utils.dart';
import 'basic_service.dart';
import 'cmd_history_details.dart';
import 'deploy_cmd.dart';
import 'la_service.dart';

part 'la_project.g.dart';

@JsonSerializable(explicitToJson: true)
@CopyWith()
class LAProject implements IsJsonSerializable<LAProject> {
  LAProject({
    String? id,
    this.longName = '',
    this.shortName = '',
    String? domain,
    this.dirName = '',
    this.useSSL = true,
    this.isCreated = false,
    this.isHub = false,
    bool? fstDeployed,
    this.additionalVariables = '',
    this.status = LAProjectStatus.created,
    this.alaInstallRelease,
    this.generatorRelease,
    this.dockerComposeRelease,
    LALatLng? mapBoundsFstPoint,
    LALatLng? mapBoundsSndPoint,
    this.theme = 'clean',
    this.mapZoom,
    this.lastCmdEntry,
    this.lastCmdDetails,
    bool? advancedEdit,
    bool? advancedTune,
    List<LAVariable>? variables,
    List<CmdHistoryEntry>? cmdHistoryEntries,
    List<LAServer>? servers,
    List<LACluster>? clusters,
    List<LAService>? services,
    List<LAServiceDeploy>? serviceDeploys,
    this.parent,
    List<LAProject>? hubs,
    int? createdAt,
    Map<String, List<String>>? serverServices,
    Map<String, List<String>>? clusterServices,
    Map<String, dynamic>? checkResults,
    Map<String, String>? runningVersions,
    Map<String, String>? selectedVersions,
  }) : id = id ?? ObjectId().toString(),
       domain = domain ?? (isHub ? 'somehubname.${parent!.domain}' : ''),
       servers = servers ?? <LAServer>[],
       clusters = clusters ?? <LACluster>[],
       services = services ?? getInitialServices(isHub),
       serviceDeploys = serviceDeploys ?? <LAServiceDeploy>[],
       variables = variables ?? <LAVariable>[],
       hubs = hubs ?? <LAProject>[],
       createdAt = createdAt ?? DateTime.now().microsecondsSinceEpoch,
       checkResults = checkResults ?? <String, dynamic>{},
       serverServices = serverServices ?? <String, List<String>>{},
       clusterServices = clusterServices ?? <String, List<String>>{},
       runningVersions = runningVersions ?? <String, String>{},
       selectedVersions = selectedVersions ?? <String, String>{},
       advancedEdit = advancedEdit ?? false,
       advancedTune = advancedTune ?? false,
       cmdHistoryEntries = cmdHistoryEntries ?? <CmdHistoryEntry>[],
       fstDeployed = fstDeployed ?? false,
       mapBoundsFstPoint = mapBoundsFstPoint ?? LALatLng.from(-44, 112),
       mapBoundsSndPoint = mapBoundsSndPoint ?? LALatLng.from(-9, 154) {
    this.services = this.services.map((LAService s) {
      s.projectId = this.id;
      return s;
    }).toList();
    if ((dirName == null || dirName!.isEmpty) && shortName.isNotEmpty) {
      dirName = suggestDirName();
    }
    // _setDefSwVersions();
    validateCreation();
  }

  /// [isHub] must be set when [yoRc] is one entry of a portal's `LA_hubs`: a hub
  /// declares its front-ends and nothing else, so reading its map against the full
  /// service list sees no spatial and no bie index and cascades regions and species
  /// back off -- the very services that make the hub a hub. What they depend on
  /// runs in the portal.
  factory LAProject.fromObject(
    Map<String, dynamic> yoRc, {
    bool debug = false,
    bool isHub = false,
    Map<String, LAReleases>? laReleases,
  }) {
    dynamic a(String tag) => yoRc['LA_$tag'];
    final LAProject p = LAProject(
      longName: yoRc['LA_project_name'] as String,
      shortName: yoRc['LA_project_shortname'] as String,
      domain: yoRc['LA_domain'] as String,
      useSSL: yoRc['LA_enable_ssl'] as bool,
      isHub: isHub,
      services: const <LAService>[],
    );
    final String domain = p.domain;
    final Map<String, List<String>> tempServerServices =
        <String, List<String>>{};

    for (final LAServiceDesc serviceDesc in LAServiceDesc.list(isHub)) {
      // The generator names a few `use` flags after something other than the
      // service (see the same mappings in toGeneratorJson and in the backend's
      // transform.js): biocache_backend is written as biocache_store. Reading
      // only the service name silently lost that, so an inventory that had
      // turned biocache-store off came back with it on -- which then turned
      // pipelines off. The service name is still tried as a fallback, for
      // inventories generated before that mapping.
      //
      // ala_bie -> species is deliberately NOT mapped here: old real inventories
      // (Canadensys) carry LA_use_species: false while clearly deploying the bie
      // (hostname and url are set), and they must keep importing as they did.
      final Map<String, String> useKeyAliases = <String, String>{
        'cas': 'CAS',
        biocacheBackend: 'biocache_store',
      };
      String n = useKeyAliases[serviceDesc.nameInt] ?? serviceDesc.nameInt;
      // The ala_bie -> species mapping is skipped for portals for the reason
      // above, but a hub's map is written by toGeneratorJson right here, which
      // always emits LA_use_species: there, false really means false, and a
      // records-only hub says so exactly like that.
      if (isHub && serviceDesc.nameInt == bie) {
        n = 'species';
      }
      final bool? useFlag =
          a('use_$n') as bool? ?? a('use_${serviceDesc.nameInt}') as bool?;
      // Branding is the one non-optional service a HUB may legitimately not
      // have: with it off the hub reuses whatever its header_and_footer_baseurl
      // serves (the portal's branding), costing no image and no volume. Every
      // other non-optional service stays forced -- the records front-end above
      // all, which is what makes it a hub.
      final bool hubDropsBranding =
          isHub && serviceDesc.nameInt == branding && useFlag == false;
      // ala_bie and images was not optional in the past
      final bool useIt =
          (!serviceDesc.optional && !hubDropsBranding) ||
          (useFlag ??
              ((serviceDesc.nameInt == 'ala_bie' && !isHub) ||
                  serviceDesc.nameInt == 'images' ||
                  serviceDesc.nameInt == biocacheCli ||
                  serviceDesc.nameInt == biocacheBackend ||
                  serviceDesc.nameInt == nameindexer));
      final LAService service = p.getService(serviceDesc.nameInt);
      p.serviceInUse(serviceDesc.nameInt, useIt);
      n = serviceDesc.nameInt == 'species_lists'
          ? 'lists'
          : serviceDesc.nameInt;
      // ignore: avoid_bool_literals_in_conditional_expressions
      final bool useSub = serviceDesc.forceSubdomain
          ? true
          : a('${n}_uses_subdomain') as bool? ?? true;
      service.usesSubdomain = useSub;
      if (debug) {
        if (kDebugMode) {
          debugPrint('domain: $domain');
        }
      }
      if (debug) {
        if (kDebugMode) {
          debugPrint(
            '$n (LA_use_$n): $useIt subdomain (LA_${n}_uses_subdomain): $useSub',
          );
        }
      }
      final String invPath = a('${n}_path') as String? ?? '';

      final String iniPath = invPath.startsWith('/')
          ? invPath.substring(1)
          : invPath;
      final String url =
          a('${n}_url') as String? ?? a('${n}_hostname') as String? ?? '';

      if (useSub) {
        service.suburl = url.replaceFirst('.$domain', '');
        service.iniPath = iniPath;
      } else {
        service.suburl = iniPath;
      }

      final String hostnames = a('${n}_hostname') as String? ?? '';

      if (debug) {
        if (kDebugMode) {
          debugPrint(
            "$n: url: $url path: '$invPath' initPath: '${service.iniPath}' useSub: $useSub suburl: ${service.suburl} hostname: $hostnames",
          );
        }
      }

      if (useIt && hostnames.isNotEmpty) {
        LAServer s;
        for (final String hostname in hostnames.split(RegExp(r'[, ]+'))) {
          if (!p.getServersNameList().contains(hostname)) {
            // id is empty when is new
            s = LAServer(
              id: ObjectId().toString(),
              name: hostname,
              projectId: p.id,
            );
            p.upsertServer(s);
          } else {
            s = p.servers.where((LAServer c) => c.name == hostname).toList()[0];
          }
          if (!tempServerServices.containsKey(s.id)) {
            tempServerServices[s.id] = List<String>.empty(growable: true);
          }
          tempServerServices[s.id]!.add(serviceDesc.nameInt);
        }
      }
    }
    // Hosts that run their services inside a docker cluster instead of directly
    // on the VM. The generated yo-rc only states *which* hosts are compose/swarm
    // hosts (`LA_docker_compose_hostname`), never which services live in the
    // cluster: that is implicit, a docker host runs its whole assignment there.
    // Without this, an inventory generated by la-docker-compose came back as a
    // plain VM project with an empty cluster, i.e. the docker leg was lost on
    // every import.
    final Map<String, DeploymentType> dockerHosts = <String, DeploymentType>{};
    for (final MapEntry<String, DeploymentType> entry
        in <String, DeploymentType>{
          'docker_compose_hostname': DeploymentType.dockerCompose,
          'docker_swarm_hostname': DeploymentType.dockerSwarm,
        }.entries) {
      final String hosts = a(entry.key) as String? ?? '';
      for (final String hostname in hosts.split(RegExp(r'[, ]+'))) {
        if (hostname.isNotEmpty) {
          dockerHosts[hostname] = entry.value;
        }
      }
    }

    for (final LAServer server in p.servers) {
      if (debug) {
        // debugPrint("server ${server.name} has ${tempServerServices[server.id]!}");
      }
      final Map<String, String> swVersions = <String, String>{};
      final dynamic impVersions = a('software_versions');
      if (impVersions != null) {
        final List<dynamic> swVersionsList =
            a('software_versions') as List<dynamic>;
        for (final dynamic swVersion in swVersionsList) {
          final List<dynamic> swList = swVersion as List<dynamic>;
          swVersions[swList[0] as String] = swList[1] as String;
        }
      }
      final List<String> assigned = tempServerServices[server.id]!;
      final DeploymentType? dockerType = dockerHosts[server.name];
      if (dockerType == null) {
        p.assign(server, assigned, swVersions, laReleases);
        continue;
      }
      // docker_compose/docker_swarm themselves stay on the VM (invariant 2 of
      // validateDataIntegrity), and so does anything the cluster cannot host.
      final List<String> clusterCandidates = assigned
          .where(
            (String s) =>
                s != dockerCompose &&
                s != dockerSwarm &&
                LAServiceDesc.listDockerCapableS.contains(s),
          )
          .toList();
      // The cluster pulls its sub-services in (pipelines drags spark, hadoop and
      // airflow along), so resolve that first: whatever the cluster ends up
      // running must not stay on the VM too, or invariant 1 breaks.
      final HashSet<String> clusterExpanded = _addSubServices(
        HashSet<String>.from(clusterCandidates),
      );
      final List<String> vmServices = assigned
          .where((String s) => !clusterExpanded.contains(s))
          .toList();
      // VM first: assignByType(vm) overwrites serverServices, the cluster branch
      // only writes clusterServices.
      p.assign(server, vmServices, swVersions, laReleases);
      p.assignByType(
        server.id,
        dockerType,
        clusterCandidates,
        swVersions,
        laReleases,
      );
    }

    // Other variables
    LAVariableDesc.map.forEach((String name, LAVariableDesc laVar) {
      final Object? varInGenJson = a('variable_$name') as Object?;
      if (varInGenJson != null) {
        p.setVariable(laVar, varInGenJson);
      }
    });
    p.additionalVariables = a('additionalVariables') as String? ?? '';
    final String? regionsMap = a('regions_map_bounds') as String?;
    if (regionsMap != null) {
      final List<dynamic> bboxD = json.decode(regionsMap) as List<dynamic>;
      final List<String> bbox = bboxD
          .map((dynamic item) => item.toString())
          .toList();
      p.mapBoundsFstPoint = LALatLng(
        latitude: double.parse(bbox[0]),
        longitude: double.parse(bbox[1]),
      );
      p.mapBoundsSndPoint = LALatLng(
        latitude: double.parse(bbox[2]),
        longitude: double.parse(bbox[3]),
      );
    }
    if (p.dirName == null || p.dirName!.isEmpty) {
      p.dirName = p.suggestDirName();
    }

    // Back-ends and their sub-services belong to the portal: a hub's service list
    // is the four hub-capable front-ends, and getService asserts on anything else.
    if (!isHub) {
      if (p.getService(cas).use) {
        p.serviceInUse(apikey, true);
        p.serviceInUse(userdetails, true);
        p.serviceInUse(casManagement, true);
      }
      if (p.getService(spatial).use) {
        p.serviceInUse(spatialService, true);
        p.serviceInUse(geoserver, true);
      }
      if (p.getService(pipelines).use) {
        p.serviceInUse(spark, true);
        p.serviceInUse(hadoop, true);
      }
      if (p.getService(events).use) {
        p.serviceInUse(eventsElasticSearch, true);
      }
      final String? biocacheHostname =
          a('biocache_backend_hostname') as String?;
      // Present but empty means "not deployed": the generator always writes the
      // key. Treating that as "biocache-store is in use" turned pipelines off on
      // every modern inventory, docker-compose ones included.
      if (biocacheHostname != null && biocacheHostname.isNotEmpty) {
        p.getService(biocacheBackend).use = true;
        p.getService(pipelines).use = false;
      }
    }
    // TODO(vjrj): map zoom
    return p;
  }

  factory LAProject.fromJson(Map<String, dynamic> json) {
    final LAProject project = _$LAProjectFromJson(json);

    // Migration: strip services removed from the toolkit (e.g. portainer) from
    // existing projects so they don't linger as "in use / not assigned".
    _pruneObsoleteServices(project);

    // CRITICAL FIX: Rebuild clusterServices from serviceDeploys if it's empty
    // This can happen when loading from server if clusterServices wasn't persisted correctly
    _rebuildEmptyClusterServices(project);

    // `parent` is not persisted (see its JsonKey), so wire the back-reference
    // for nested hubs here instead of relying on the UI's onOpenHub. Without
    // this, any hub reached by another route hits the `parent!` unwraps in
    // toGeneratorJson()/getServiceE()/Api.saveProject().
    for (final LAProject hub in project.hubs) {
      hub.parent = project;
      // A hub may place services on the portal's compose clusters, which only
      // resolve once `parent` is set: its own constructor could neither rebuild
      // those assignments from serviceDeploys nor tell them from orphans.
      _rebuildEmptyClusterServices(hub);
      hub.validateCreation();
    }

    // Skip the parent check while deserializing: a nested hub is built by its
    // own fromJson *before* the enclosing project's, so at that point its
    // parent is necessarily still null. The loop above is what satisfies it.
    final List<String> integrityErrors = project.validateDataIntegrity(
      checkParent: false,
    );
    if (integrityErrors.isNotEmpty) {
      if (kDebugMode) {
        debugPrint(
          '⚠️  Data integrity issues detected in project "${project.shortName}":',
        );
        for (final String error in integrityErrors) {
          debugPrint('  - $error');
        }
      }
    }

    return project;
  }

  // Services removed from the toolkit that must be stripped from existing
  // projects on load. Explicit list to avoid pruning unexpected data.
  static const Set<String> _obsoleteServiceNames = <String>{'portainer'};

  /// Migration: remove obsolete services (and their assignments/deploys) from a
  /// loaded project so they don't surface in the UI or the "not assigned" lint.
  static void _pruneObsoleteServices(LAProject project) {
    bool isObsolete(String nameInt) => _obsoleteServiceNames.contains(nameInt);
    final Set<String> obsoleteIds = project.services
        .where((LAService s) => isObsolete(s.nameInt))
        .map((LAService s) => s.id)
        .toSet();
    final bool present =
        obsoleteIds.isNotEmpty ||
        project.serverServices.values.any(
          (List<String> names) => names.any(isObsolete),
        ) ||
        project.clusterServices.values.any(
          (List<String> names) => names.any(isObsolete),
        );
    if (!present) {
      return;
    }
    project.services.removeWhere((LAService s) => isObsolete(s.nameInt));
    for (final List<String> names in project.serverServices.values) {
      names.removeWhere(isObsolete);
    }
    for (final List<String> names in project.clusterServices.values) {
      names.removeWhere(isObsolete);
    }
    project.serviceDeploys.removeWhere(
      (LAServiceDeploy sd) => obsoleteIds.contains(sd.serviceId),
    );
    project.selectedVersions.removeWhere(
      (String nameInt, _) => isObsolete(nameInt),
    );
    if (kDebugMode) {
      debugPrint(
        'Migration: pruned obsolete services $_obsoleteServiceNames '
        'from "${project.shortName}"',
      );
    }
  }

  /// Rebuilds clusterServices from serviceDeploys if empty clusters are found
  /// This handles the case where data was loaded from server but clusterServices wasn't persisted
  /// CRITICAL: Only includes services that are NOT already in serverServices (prevents duplicates)
  static void _rebuildEmptyClusterServices(LAProject project) {
    bool rebuilt = false;

    // Find clusters that have no services assigned but have serviceDeploys.
    // Through `placement`, so a hub's deploys on the portal's clusters count.
    for (final LACluster cluster in project.placement.clusters) {
      // Skip if cluster.serverId is null (can't have duplicates if not linked to server)
      if (cluster.serverId == null) {
        continue;
      }

      final List<String> servicesInCluster =
          project.clusterServices[cluster.id] ?? <String>[];

      // If cluster is empty, try to rebuild from serviceDeploys
      if (servicesInCluster.isEmpty) {
        // Get services already assigned to this server's VM
        final List<String> servicesInServerVM =
            project.serverServices[cluster.serverId] ?? <String>[];

        final List<String> servicesFromDeploys = project.serviceDeploys
            .where((LAServiceDeploy sd) {
              // Match by clusterId first (if explicitly set)
              if (sd.clusterId == cluster.id) {
                return true;
              }
              // If clusterId is null/empty, match by serverId and type
              if ((sd.clusterId == null || sd.clusterId!.isEmpty) &&
                  sd.serverId == cluster.serverId &&
                  sd.type == cluster.type) {
                return true;
              }
              return false;
            })
            .map((LAServiceDeploy sd) {
              final LAService? service = project.services.firstWhereOrNull(
                (LAService s) => s.id == sd.serviceId,
              );
              return service?.nameInt;
            })
            .whereType<String>()
            // CRITICAL: Exclude services already in serverServices to prevent duplicates
            .where(
              (String serviceName) => !servicesInServerVM.contains(serviceName),
            )
            .toList();

        if (servicesFromDeploys.isNotEmpty) {
          project.clusterServices[cluster.id] = servicesFromDeploys;
          rebuilt = true;
          if (kDebugMode) {
            debugPrint(
              '🔧 Rebuilt clusterServices for ${cluster.name}: ${servicesFromDeploys.join(", ")}',
            );
          }
        }
      }
    }

    if (rebuilt && kDebugMode) {
      debugPrint('✅ clusterServices rebuilt from serviceDeploys');
    }
  }

  // Basic -----
  String id;
  String longName;
  String shortName;
  String? dirName;
  String domain;
  bool useSSL;
  bool isHub;

  // Additional -----
  String theme;
  LALatLng mapBoundsFstPoint;
  LALatLng mapBoundsSndPoint;
  double? mapZoom;
  String additionalVariables;
  int createdAt;

  // Software -----
  String? alaInstallRelease;
  String? generatorRelease;
  String? dockerComposeRelease;

  // Status -----
  // @JsonKey(ignore: true)
  LAProjectStatus status;
  bool isCreated;
  bool fstDeployed;
  bool advancedEdit;
  bool advancedTune;
  @JsonKey(includeToJson: false, includeFromJson: false)
  Map<String, dynamic> checkResults;

  // Relations -----
  List<LAServer> servers;
  List<LACluster> clusters;
  List<LAService> services;

  // Mapped by server.id - serviceNames
  Map<String, List<String>> serverServices;

  // Mapped by cluster.id - serviceNames
  Map<String, List<String>> clusterServices;
  List<CmdHistoryEntry> cmdHistoryEntries;
  List<LAServiceDeploy> serviceDeploys;
  List<LAVariable> variables;
  List<LAProject> hubs;
  @JsonKey(includeToJson: false, includeFromJson: false)
  LAProject? parent;
  @JsonKey(includeToJson: false, includeFromJson: false)
  Map<String, String> runningVersions;

  // In-memory storage for user-selected versions per service (not persisted to avoid BD changes)
  @JsonKey(includeToJson: false, includeFromJson: false)
  Map<String, String> selectedVersions;

  // Logs history -----
  CmdHistoryEntry? lastCmdEntry;
  @JsonKey(includeToJson: false, includeFromJson: false)
  CmdHistoryDetails? lastCmdDetails;
  @JsonKey(includeToJson: false, includeFromJson: false)
  Tuple2<List<ProdServiceDesc>, HostsServicesChecks>? servicesToMonitor;

  int? clientMigration;

  DateTime? lastSwCheck;

  @JsonKey(includeToJson: false, includeFromJson: false)
  LAServer? masterPipelinesServer;

  int numServers() => servers.length;

  LatLng getCenter() {
    return MapUtils.center(mapBoundsFstPoint, mapBoundsSndPoint);
  }

  bool validateCreation({bool debug = true}) {
    bool valid = true;
    LAProjectStatus tempStatus = LAProjectStatus.created;
    // A nested hub is constructed by its own fromJson before the enclosing
    // portal wires `parent`, and its clusterServices are keyed by the portal's
    // clusters: sweeping them now would wipe the hub's placement on every
    // load. The portal's fromJson re-validates each hub once linked.
    final bool placementResolvable = !isHub || parent != null;
    final bool serverOrphans = serverServices.keys.any(
      (String serverId) => !servers.any((LAServer s) => s.id == serverId),
    );
    final bool clusterOrphans =
        placementResolvable &&
        clusterServices.keys.any(
          (String clusterId) => placement.clusterById(clusterId) == null,
        );
    if (serverOrphans || clusterOrphans) {
      final String msgErr =
          'Assignments in $longName ($id) reference servers or clusters that do not exist (serverServices: ${serverServices.length} servers: ${servers.length}, clusterServices: ${clusterServices.length} clusters: ${clusters.length})';
      if (kDebugMode) {
        debugPrint(msgErr);
        debugPrint('servers (${servers.length}): $servers');
        debugPrint(
          'serverServices (${serverServices.length}): $serverServices',
        );
        debugPrint('clusters (${clusters.length}): $clusters');
        debugPrint(
          'clusterServices (${clusterServices.length}): $clusterServices',
        );
        debugPrint('Remove orphans');
      }
      // FIXME: In the backend, there are still inconsistencies
      serverServices.removeWhere(
        (String serverId, _) =>
            !servers.any((LAServer server) => server.id == serverId),
      );
      clusterServices.removeWhere(
        (String clusterId, _) => placement.clusterById(clusterId) == null,
      );
    }

    valid =
        valid &&
        LARegExp.projectNameRegexp.hasMatch(longName) &&
        LARegExp.shortNameRegexp.hasMatch(shortName) &&
        LARegExp.domainRegexp.hasMatch(domain) &&
        // Hybrid portals deploy through both ala-install (VM leg) and
        // la-docker-compose (docker leg), so both releases are required.
        (isHybrid
            ? (alaInstallRelease != null && dockerComposeRelease != null)
            : (alaInstallRelease != null || dockerComposeRelease != null)) &&
        generatorRelease != null;
    if (valid) {
      tempStatus = LAProjectStatus.basicDefined;
    }
    if (debug) {
      if (kDebugMode) {
        debugPrint("Step 1 valid: ${valid ? 'yes' : 'no'}");
      }
    }

    valid = valid && servers.isNotEmpty;
    if (valid) {
      for (final LAServer s in servers) {
        valid = valid && LARegExp.hostnameRegexp.hasMatch(s.name);
      }
    }
    if (debug) {
      if (kDebugMode) {
        debugPrint("Step 2 valid: ${valid ? 'yes' : 'no'}");
      }
    }
    // If the previous steps are correct, this is also correct

    valid = valid && allServicesAssigned();
    if (debug) {
      if (kDebugMode) {
        debugPrint("Step 3 valid: ${valid ? 'yes' : 'no'}");
      }
    }

    if (valid) {
      for (final LAServer s in servers) {
        valid = valid && LARegExp.ip.hasMatch(s.ip);
        valid = valid && s.sshKey != null;
      }
    }
    if (debug) {
      if (kDebugMode) {
        debugPrint("Step 4 valid: ${valid ? 'yes' : 'no'}");
      }
    }

    isCreated = valid;
    if (isCreated && !allServersWithServicesReady()) {
      tempStatus = LAProjectStatus.advancedDefined;
    }
    if (isCreated && fstDeployed && allServersWithServicesReady()) {
      tempStatus = LAProjectStatus.firstDeploy;
    }
    /* if (isCreated &&
        allServersWithServicesReady() &&
        this.tempStatus.value < tempStatus.value) setProjectStatus(tempStatus); */
    // Only update tempStatus if is better
    if (status.value < tempStatus.value) {
      status = tempStatus;
    }
    if (debug) {
      if (kDebugMode) {
        debugPrint(
          "Valid at end: ${valid ? 'yes' : 'no'}, tempStatus: ${status.title(isHub)}",
        );
      }
    }
    return valid;
  }

  bool allServicesAssigned({bool debug = false}) {
    final List<String> difference = servicesNotAssigned();
    final bool ok = difference.isEmpty;

    if (!ok && debug) {
      if (kDebugMode) {
        debugPrint(
          'Not the same services in use ${getServicesNameListInUse().length} as assigned ${getServicesAssigned().length}',
        );
        debugPrint(
          "Services unassigned: ${getServicesNameListInUse().where((String s) => !getServicesAssigned().contains(s)).toList().join(',')}",
        );
      }
    }
    getServicesNameListInUse().forEach((String service) {
      ok && getHostnames(service).isNotEmpty;
    });
    return ok;
  }

  List<String> servicesNotAssigned() {
    final List<String> stranded = servicesWithNowhereToRun();
    return _servicesNotAssignedRaw()
        .where((String s) => !stranded.contains(s))
        .toList();
  }

  List<String> _servicesNotAssignedRaw() {
    final List<String> difference = getServicesNameListInUse()
        .toSet()
        .difference(getServicesAssigned().toSet())
        .toList();
    return difference;
  }

  /// Services in use that no server of this project is able to host.
  ///
  /// A docker-compose host runs the services of its cluster, and a cluster only
  /// takes services with docker support (see [getServerServicesAssignable]). So
  /// when every server is a docker-compose host, anything without docker support
  /// -- the legacy standalone solr and biocache-store path, which la-compose does
  /// not implement, it indexes with pipelines + solrcloud -- has nowhere to go.
  ///
  /// Several of those are on by default (`initUse: true`), so a brand new project
  /// used to dead-end here: they could not be assigned anywhere, and while they
  /// stayed in use [allServicesAssigned] never became true. Reported as a warning
  /// naming them instead, so the user knows what to turn off and why.
  ///
  /// Mixed projects are deliberately left alone: as long as one plain VM exists,
  /// these services still have a home and nothing is stranded.
  List<String> servicesWithNowhereToRun() {
    // A hub only ever runs the four hub-capable services, all of them docker-capable,
    // so nothing of its own can be stranded; an orphan hub has no parent to inherit a
    // placement from and is reported by validateCreation instead.
    if (isHub || !hasAnyServerWithDockerCompose()) {
      return <String>[];
    }
    final bool someServerTakesVMServices = servers.any(
      (LAServer s) =>
          !getServerServices(serverId: s.id).contains(dockerCompose),
    );
    if (someServerTakesVMServices) {
      return <String>[];
    }
    return _servicesNotAssignedRaw()
        .where((String s) => !LAServiceDesc.listDockerCapableS.contains(s))
        .toList();
  }

  /// Services in use that run only on staging compose hosts: no VM and no
  /// production cluster has them, so production hosts (and the public DNS,
  /// which points at production) do not reach them. Expected while a service
  /// is tried before its cutover; worth knowing before relying on it.
  List<String> servicesOnlyInStaging() {
    final List<String> result = <String>[];
    for (final String name in getServicesNameListInUse()) {
      final LAServiceDesc desc = LAServiceDesc.get(name);
      if (name == dockerCompose || desc.isSubService) {
        continue;
      }
      final List<LAServiceDeploy> deploys = getServiceDeploysForSomeService(
        name,
      );
      if (deploys.isEmpty) {
        continue;
      }
      final bool onlyStaging = deploys.every(
        (LAServiceDeploy sd) =>
            sd.clusterId != null &&
            placement.clusterById(sd.clusterId)?.stage == ClusterStage.staging,
      );
      if (onlyStaging) {
        result.add(name);
      }
    }
    return result;
  }

  List<LAServer> serversWithServices() {
    return servers.where((LAServer s) {
      final bool hasServerServices =
          serverServices[s.id] != null && serverServices[s.id]!.isNotEmpty;
      if (hasServerServices) {
        return true;
      }

      // Check if any cluster on this server has services
      final bool hasClusterServices = clusters
          .where((LACluster c) => c.serverId == s.id)
          .any(
            (LACluster c) =>
                clusterServices[c.id] != null &&
                clusterServices[c.id]!.isNotEmpty,
          );
      return hasClusterServices;
    }).toList();
  }

  bool allServersWithIPs() {
    bool allReady = true;
    for (final LAServer s in servers) {
      allReady = allReady && LARegExp.ip.hasMatch(s.ip);
    }
    return allReady;
  }

  bool allServersWithSshKeys() {
    bool allReady = true;
    for (final LAServer s in servers) {
      allReady = allReady && s.sshKey != null;
    }
    return allReady;
  }

  bool hasDockerSupportedServicesInUse() {
    return services.any(
      (LAService s) => s.use && LAServiceDesc.get(s.nameInt).dockerSupport,
    );
  }

  bool hasAnyServerWithDockerCompose() {
    return getServiceDeploysForSomeService(dockerCompose).isNotEmpty;
  }

  bool allServersWithServicesReady() {
    bool allReady = true && serversWithServices().isNotEmpty;
    serversWithServices().forEach((LAServer s) {
      allReady = allReady && s.isReady();
    });
    return allReady;
  }

  bool allServersWithSshReady() {
    bool allReady = true && serversWithServices().isNotEmpty;
    serversWithServices().forEach((LAServer s) {
      allReady = allReady && s.isSshReady();
    });
    return allReady;
  }

  bool allServersWithSupportedOs(String name, String version) {
    for (final LAServer s in serversWithServices()) {
      if (s.osName != name || v(s.osVersion).compareTo(v(version)) < 0) {
        return false;
      }
    }
    return true;
  }

  /// Validates critical invariants for data consistency:
  /// 1. No service can be assigned to both a VM (serverServices) and a cluster (clusterServices) for the same server
  /// 2. Docker services (dockerSwarm, dockerCompose) should only be in serverServices, never in clusterServices
  /// 3. A VM cannot have multiple docker-compose or docker-swarm clusters of the same type
  /// Returns a list of validation errors (empty if all valid)
  ///
  /// [checkParent] disables check 4 for callers that run before hub parents
  /// have been wired (see [LAProject.fromJson]).
  List<String> validateDataIntegrity({bool checkParent = true}) {
    final List<String> errors = <String>[];

    // Check 1: No service duplication between serverServices and clusterServices for the same server
    for (final LAServer server in servers) {
      final List<String> servicesInVM = serverServices[server.id] ?? <String>[];

      // Get all services in clusters for this server
      final Set<String> servicesInClusters = <String>{};
      for (final LACluster cluster in clusters.where(
        (LACluster c) => c.serverId == server.id,
      )) {
        final List<String> clusterServices =
            this.clusterServices[cluster.id] ?? <String>[];
        servicesInClusters.addAll(clusterServices);
      }

      // Check for overlap
      final Set<String> overlap = servicesInVM.toSet().intersection(
        servicesInClusters,
      );
      if (overlap.isNotEmpty) {
        errors.add(
          'Server "${server.name}" (${server.id}) has services assigned to both VM and cluster(s): ${overlap.join(", ")}',
        );
      }

      // Check 2: Docker services should never be in clusterServices
      for (final String service in servicesInClusters) {
        if (service == dockerSwarm || service == dockerCompose) {
          errors.add(
            'Server "${server.name}" (${server.id}) has docker service "$service" incorrectly assigned to cluster instead of VM',
          );
        }
      }
    }

    // Check 3: No multiple docker-compose clusters per VM
    for (final LAServer server in servers) {
      final List<LACluster> dockerComposeClusters = clusters
          .where(
            (LACluster c) =>
                c.serverId == server.id &&
                c.type == DeploymentType.dockerCompose,
          )
          .toList();
      if (dockerComposeClusters.length > 1) {
        errors.add(
          'Server "${server.name}" (${server.id}) has ${dockerComposeClusters.length} docker-compose clusters (expected 0 or 1)',
        );
      }

      final List<LACluster> dockerSwarmClusters = clusters
          .where(
            (LACluster c) =>
                c.serverId == server.id && c.type == DeploymentType.dockerSwarm,
          )
          .toList();
      if (dockerSwarmClusters.length > 1) {
        errors.add(
          'Server "${server.name}" (${server.id}) has ${dockerSwarmClusters.length} docker-swarm clusters (expected 0 or 1)',
        );
      }
    }

    // Check 4: Hub projects must have a parent assigned at runtime
    // NOTE: parent is not persisted in JSON and is assigned post-deserialization,
    // so this cannot be an assert in the constructor.
    if (checkParent && isHub && parent == null) {
      errors.add(
        'Hub project "$shortName" has no parent assigned (parent is null)',
      );
    }

    // Check 5: Docker clusters must have a carrier host. The UI walks users
    // into this (create server -> tick "docker compose" -> a cluster appears),
    // and a cluster without a machine under it is not deployable (gh-25).
    for (final LACluster cluster in clusters.where(
      (LACluster c) =>
          c.type == DeploymentType.dockerCompose ||
          c.type == DeploymentType.dockerSwarm,
    )) {
      if (cluster.serverId == null || cluster.serverId!.isEmpty) {
        errors.add(
          'Cluster "${cluster.name}" (${cluster.type.name}) has no carrier host: assign it to a server',
        );
      } else if (!servers.any((LAServer s) => s.id == cluster.serverId)) {
        errors.add(
          'Cluster "${cluster.name}" (${cluster.type.name}) points to a server (${cluster.serverId}) that does not exist',
        );
      }
    }

    // Check 6: a hub's deploys may reference the portal's clusters; those
    // must exist somewhere the hub can resolve them (here or in the parent).
    if (!isHub || checkParent || parent != null) {
      for (final LAServiceDeploy sd in serviceDeploys) {
        if (sd.clusterId != null &&
            sd.clusterId!.isNotEmpty &&
            placement.clusterById(sd.clusterId) == null) {
          errors.add(
            'ServiceDeploy ${sd.id} references cluster ${sd.clusterId} which exists neither in this project nor in its parent',
          );
        }
      }
    }

    return errors;
  }

  /// Returns a full detached copy of [source] as a new independent project:
  /// fresh ids for the project and every nested entity (servers, clusters,
  /// services, serviceDeploys, variables, hubs) with all cross-references
  /// remapped. The copy may reuse the original shortName, longName and domain
  /// (they are what shows up in the portal); projects are told apart by their
  /// [newDirName]. Server names (and aliases) get a suffix derived from
  /// [newDirName] because they are used as ssh host aliases in the global assh
  /// config, so reusing them across projects would collide. IPs and ssh keys
  /// are kept; per-machine state (connectivity, deploy status, cmd history) is
  /// reset.
  static LAProject duplicate(
    LAProject source, {
    required String newShortName,
    required String newLongName,
    required String newDomain,
    required String newDirName,
  }) {
    final LAProject clone = LAProject.fromJson(
      json.decode(json.encode(source.toJson())) as Map<String, dynamic>,
    );
    final String suffix = _sanitizeServerSuffix(newDirName);
    final Map<String, String> portalIdMap = _remapAsDuplicate(
      clone,
      newShortName: newShortName,
      newLongName: newLongName,
      newDomain: newDomain,
      newDirName: newDirName,
      serverSuffix: suffix,
    );
    for (final LAProject hub in clone.hubs) {
      final String hubDomain = hub.domain.endsWith('.${source.domain}')
          ? '${hub.domain.substring(0, hub.domain.length - source.domain.length - 1)}.$newDomain'
          : hub.domain;
      // A hub placed on the portal's compose cluster references the portal's
      // ids: they must follow the portal's remap, or the clone's hub would
      // still point at the SOURCE portal's cluster.
      _remapAsDuplicate(
        hub,
        newShortName: '${hub.shortName}-$suffix',
        newLongName: '${hub.longName} ($newShortName)',
        newDomain: hubDomain,
        serverSuffix: suffix,
        inheritedIdMap: portalIdMap,
      );
      // hub.dirName keeps its suggested value (derived from its shortName);
      // hub inventories live inside the parent's config directory.
      hub.parent = clone;
    }
    final List<String> integrityErrors = clone.validateDataIntegrity();
    if (integrityErrors.isNotEmpty && kDebugMode) {
      debugPrint(
        '⚠️  Data integrity issues in duplicated project "$newShortName":',
      );
      for (final String error in integrityErrors) {
        debugPrint('  - $error');
      }
    }
    return clone;
  }

  /// Regenerates all ids of [p] and its nested entities in place, remapping
  /// cross-references (gateways, cluster.serverId, serviceDeploys,
  /// serverServices/clusterServices keys) and resetting non-portable state.
  static Map<String, String> _remapAsDuplicate(
    LAProject p, {
    required String newShortName,
    required String newLongName,
    required String newDomain,
    required String serverSuffix,
    String? newDirName,
    Map<String, String>? inheritedIdMap,
  }) {
    final Map<String, String> idMap = <String, String>{...?inheritedIdMap};

    p.id = ObjectId().toString();
    p.shortName = newShortName;
    p.longName = newLongName;
    p.domain = newDomain;
    p.createdAt = DateTime.now().microsecondsSinceEpoch;
    p.fstDeployed = false;
    p.cmdHistoryEntries = <CmdHistoryEntry>[];
    p.lastCmdEntry = null;
    p.lastCmdDetails = null;
    p.checkResults = <String, dynamic>{};
    p.runningVersions = <String, String>{};
    p.lastSwCheck = null;

    for (final LAServer s in p.servers) {
      idMap[s.id] = ObjectId().toString();
    }
    for (final LACluster c in p.clusters) {
      idMap[c.id] = ObjectId().toString();
    }
    for (final LAService s in p.services) {
      idMap[s.id] = ObjectId().toString();
    }

    for (final LAServer s in p.servers) {
      s.id = idMap[s.id]!;
      s.projectId = p.id;
      // Server names and aliases are ssh host aliases in the merged assh
      // config, shared by all projects: they must not collide with the source.
      s.name = '${s.name}-$serverSuffix';
      s.aliases = s.aliases
          .map((String alias) => '$alias-$serverSuffix')
          .toList();
      s.gateways = s.gateways
          .map((String gwId) => idMap[gwId] ?? gwId)
          .toList();
      s.reachable = ServiceStatus.unknown;
      s.sshReachable = ServiceStatus.unknown;
      s.sudoEnabled = ServiceStatus.unknown;
      s.osName = '';
      s.osVersion = '';
    }
    for (final LACluster c in p.clusters) {
      c.id = idMap[c.id]!;
      c.projectId = p.id;
      if (c.serverId != null) {
        c.serverId = idMap[c.serverId!] ?? c.serverId;
      }
    }
    for (final LAService s in p.services) {
      s.id = idMap[s.id]!;
      s.projectId = p.id;
    }
    for (final LAVariable v in p.variables) {
      v.id = ObjectId().toString();
      v.projectId = p.id;
    }
    for (final LAServiceDeploy sd in p.serviceDeploys) {
      sd.id = ObjectId().toString();
      sd.projectId = p.id;
      sd.serviceId = idMap[sd.serviceId] ?? sd.serviceId;
      if (sd.serverId != null) {
        sd.serverId = idMap[sd.serverId!] ?? sd.serverId;
      }
      if (sd.clusterId != null) {
        sd.clusterId = idMap[sd.clusterId!] ?? sd.clusterId;
      }
      sd.status = ServiceStatus.unknown;
      sd.checkedAt = null;
      sd.softwareVersions = <String, String>{};
    }
    p.serverServices = p.serverServices.map(
      (String serverId, List<String> services) =>
          MapEntry<String, List<String>>(idMap[serverId] ?? serverId, services),
    );
    p.clusterServices = p.clusterServices.map(
      (String clusterId, List<String> services) =>
          MapEntry<String, List<String>>(
            idMap[clusterId] ?? clusterId,
            services,
          ),
    );
    p.dirName = newDirName ?? p.suggestDirName();
    return idMap;
  }

  /// Converts a project short name into a suffix valid for server names
  /// (LARegExp.hostnameRegexp).
  static String _sanitizeServerSuffix(String shortName) {
    String result = shortName
        .toLowerCase()
        .replaceAll(RegExp(r'\s+'), '-')
        .replaceAll(RegExp(r'[^a-z0-9_.\-]'), '')
        .replaceAll(RegExp(r'-+'), '-');
    result = result.replaceAll(RegExp(r'^-+|-+$'), '');
    if (result.isEmpty) {
      result = 'copy';
    }
    return result.length > 20 ? result.substring(0, 20) : result;
  }

  List<String> getServersNameList() {
    return servers.map((LAServer s) => s.name).toList();
  }

  List<String> getServicesNameListInUse() {
    return services
        .where((LAService service) => service.use)
        .map((LAService service) => service.nameInt)
        .toList();
  }

  List<String> getServicesNameListNotInUse() {
    return services
        .where((LAService service) => !service.use)
        .map((LAService service) => service.nameInt)
        .toList();
  }

  List<String> getServicesAssigned([bool onlyDocker = false]) {
    final Set<String> selected = <String>{};
    if (!onlyDocker) {
      serverServices.forEach(
        (String id, List<String> service) => selected.addAll(service),
      );
    }
    clusterServices.forEach(
      (String id, List<String> service) => selected.addAll(service),
    );
    return selected.toList();
  }

  @override
  Map<String, dynamic> toJson() => _$LAProjectToJson(this);

  @override
  String toString() {
    String? sToS;
    String? cToS;
    try {
      sToS = serverServices.entries
          .map(
            (MapEntry<String, List<String>> entry) =>
                '${servers.firstWhereOrNull((LAServer server) => server.id == entry.key)?.name ?? entry.key} has ${entry.value}',
          )
          .toList()
          .join('\n');
      cToS = clusterServices.entries
          .map(
            (MapEntry<String, List<String>> entry) =>
                '${clusters.firstWhereOrNull((LACluster cluster) => cluster.id == entry.key)?.name ?? entry.key} has ${entry.value}',
          )
          .toList()
          .join('\n');
    } catch (e) {
      if (kDebugMode) {
        debugPrint('Error in toString: $e');
      }
    }
    return '''
PROJECT: longName: $longName ($shortName) dirName: $dirName domain: $domain, ssl: $useSSL, hub: $isHub, allWServReady: ___${allServersWithServicesReady()}___
isHub: $isHub isCreated: $isCreated fstDeployed: $fstDeployed validCreated: ${validateCreation()}, status: __${status.title(isHub)}__, ala-install: $alaInstallRelease, generator: $generatorRelease
lastCmdEntry ${lastCmdEntry != null ? lastCmdEntry!.deployCmd.toString() : 'none'} map: $mapBoundsFstPoint $mapBoundsSndPoint, zoom: $mapZoom
servers (${servers.length}): ${servers.join('| ')}
clusters (${clusters.length}): ${clusters.join('| ')}
services (${services.length})
serviceDeploys (${serviceDeploys.length})
servers-services (${serverServices.length}): 
${sToS ?? "Some error in serversToServices"}
cluster-services (${clusterServices.length}):
${cToS ?? "Some error in clusterToServices"}
services selected (${getServicesAssigned().length}): [${getServicesAssigned().join(', ')}]
services in use (${getServicesNameListInUse().length}): [${getServicesNameListInUse().join(', ')}]
services not in use (${getServicesNameListNotInUse().length}): [${getServicesNameListNotInUse().join(', ')}]
check results length: ${checkResults.length}''';
  }

  //static List<LAService> initialServices = getInitialServices(id);

  static List<LAService> getInitialServices(bool isHub) {
    final List<LAService> services = <LAService>[];
    final List<LAServiceDesc> availableService = LAServiceDesc.list(isHub);
    for (final LAServiceDesc desc in availableService) {
      final LAService initialService = LAService.fromDesc(desc, '');
      if (isHub) {
        initialService.iniPath = initialService.suburl;
        initialService.suburl = 'hub';
        if (initialService.nameInt == 'branding') {
          initialService.iniPath = '';
        }
      }
      services.add(initialService);
    }
    return services;
  }

  LAService getServiceE(LAServiceName nameInt) {
    return getService(nameInt.toS());
  }

  bool isDependencySatisfied(LAServiceName? dependency) {
    if (dependency == null) {
      return true;
    }
    final bool isHub = this.isHub;
    final LAProject targetProject = isHub ? parent! : this;

    // Direct dependency check
    if (targetProject.getServiceE(dependency).use) {
      return true;
    }

    // Semantic alternative: docker_compose can satisfy docker_swarm
    if (dependency == LAServiceName.docker_swarm &&
        targetProject.getServiceE(LAServiceName.docker_compose).use) {
      return true;
    }

    return false;
  }

  LAService getService(String nameInt) {
    if (!kReleaseMode) {
      assert(
        LAServiceDesc.listS(isHub).contains(nameInt) == true,
        'Trying to get $nameInt service while not present in service lists and hub=$isHub',
      );
    }
    final LAService curService = services.firstWhere(
      (LAService s) => s.nameInt == nameInt,
      orElse: () {
        // debugPrint("Creating service $nameInt as is not present");
        final LAService newService = LAService.fromDesc(
          LAServiceDesc.get(nameInt),
          id,
        );
        services.add(newService);
        return newService;
      },
    );
    if (!kReleaseMode) {
      assert(
        services.where((LAService s) => s.nameInt == nameInt).length == 1,
        'Warn, duplicate service $nameInt',
      );
    }
    return curService;
  }

  String get projectName => isHub ? 'Data Hub' : 'Project';

  String get portalName => isHub ? 'hub' : 'portal';

  // ignore: non_constant_identifier_names
  String get PortalName => isHub ? 'Hub' : 'Portal';

  LAVariable getVariable(String nameInt) {
    final LAVariable laVar = variables.firstWhere(
      (LAVariable v) => v.nameInt == nameInt,
      orElse: () => LAVariable.fromDesc(LAVariableDesc.get(nameInt), id),
    );
    return laVar;
  }

  LAVariable? getVariableOrNull(String nameInt) {
    final LAVariable? laVar = variables.firstWhereOrNull(
      (LAVariable v) => v.nameInt == nameInt,
    );
    return laVar;
  }

  Object? getVariableValue(String nameInt) {
    final LAVariable variable = getVariable(nameInt);
    final LAVariableDesc desc = LAVariableDesc.get(nameInt);
    // Forced variables (e.g. oidc_use, always-on) ignore any stored value and
    // always use their defValue, overwriting a previously persisted value.
    if (desc.forced && desc.defValue != null) {
      final Object? forced = _callDefValue(desc.defValue, this);
      if (forced != null && variable.value != forced) {
        setVariable(desc, forced);
      }
      return forced;
    }
    final bool isEmpty = variable.value == null;
    final Object? value = variable.value ??= desc.defValue != null
        ? _callDefValue(desc.defValue, this)
        : null;
    if (isEmpty && value != null) {
      setVariable(desc, value);
    }
    return value;
  }

  /// The body the backend stores for this project (add-projects,
  /// update-project): the model plus its generator map and its parent id.
  Map<String, dynamic> toApiJson() {
    // toGeneratorJson() materialises the defaulted variables onto the project
    // (getVariableValue -> setVariable). Run it FIRST so toJson() sees them;
    // otherwise a freshly created project is persisted without its defaults
    // and they are re-created with new ids on the next save.
    final Map<String, dynamic> projectGenJson = toGeneratorJson();
    final Map<String, dynamic> projectJ = toJson();
    projectJ['genConf'] = projectGenJson;
    projectJ['parent'] = parent?.id;
    return projectJ;
  }

  /// What [nameInt] defaults to for this project, whatever value it holds.
  Object? variableDefault(String nameInt) {
    final LAVariableDesc desc = LAVariableDesc.get(nameInt);
    return desc.defValue == null ? null : _callDefValue(desc.defValue, this);
  }

  Object? _callDefValue(dynamic defValue, LAProject project) {
    // ignore: avoid_dynamic_calls
    return defValue(project);
  }

  String? getSwVersionOfService(String nameInt) {
    final List<LAServiceDeploy> deploys = getServiceDeploysForSomeService(
      nameInt,
    );
    final String? swVersion = deploys.isEmpty
        ? null
        : deploys.first.softwareVersions[nameInt];
    return swVersion;
  }

  bool isStringVariableNullOrEmpty(String nameInt) {
    final LAVariable variable = getVariable(nameInt);
    final bool isNull = variable.value == null;
    if (isNull) {
      return true;
    }
    return variable.value.toString().isEmpty;
  }

  void setVariable(LAVariableDesc variableDesc, Object value) {
    final LAVariable cur = getVariable(
      variableDesc.nameInt,
    ).copyWith(value: value);
    variables.removeWhere((LAVariable v) => v.nameInt == variableDesc.nameInt);
    variables.add(cur);
  }

  List<String> getServicesNameListInServer(String serverId) {
    return serverServices[serverId] ?? <String>[];
  }

  void upsertServer(LAServer laServer) {
    servers = LAServer.upsertByName(servers, laServer);
    final LAServer upsertServer = servers.firstWhereOrNull(
      (LAServer s) => s.name == laServer.name,
    )!;
    _cleanServerServices(upsertServer);
  }

  void upsertById(LAServer laServer) {
    servers = LAServer.upsertById(servers, laServer);
    _cleanServerServices(laServer);
  }

  void _cleanServerServices(LAServer laServer) {
    if (!serverServices.containsKey(laServer.id)) {
      serverServices[laServer.id] = <String>[];
    }
  }

  void assign(
    LAServer server,
    List<String> assignedServices, [
    Map<String, String>? softwareVersions,
    Map<String, LAReleases>? laReleases,
  ]) {
    assignByType(
      server.id,
      DeploymentType.vm,
      assignedServices,
      softwareVersions,
      laReleases,
    );
  }

  void assignByType(
    String sOrCId,
    DeploymentType type,
    List<String> assignedServices, [
    Map<String, String>? softwareVersions,
    Map<String, LAReleases>? laReleases,
  ]) {
    if (kDebugMode) {
      debugPrint(
        '📝 assignByType: sOrCId=$sOrCId, type=$type, services=$assignedServices',
      );
    }
    final bool isServer = type == DeploymentType.vm;
    String? serverId = isServer ? sOrCId : null;
    String? clusterId = !isServer ? sOrCId : null;

    if (!isServer) {
      final LAServer? potentialServer = getServerById(sOrCId);
      if (potentialServer != null) {
        if (kDebugMode) {
          debugPrint(
            '  🔍 Detected serverId passed for non-VM deployment: ${potentialServer.name}',
          );
        }
        serverId = potentialServer.id;
        LACluster? cluster = clusters.firstWhereOrNull(
          (LACluster c) => c.serverId == serverId && c.type == type,
        );
        if (cluster == null) {
          if (kDebugMode) {
            debugPrint('  📦 Cluster not found, creating new cluster...');
          }
          _addDockerClusterIfNotExists(serverId: serverId, type: type);
          cluster = clusters.firstWhereOrNull(
            (LACluster c) => c.serverId == serverId && c.type == type,
          );
          if (kDebugMode) {
            debugPrint(
              '  ✓ Cluster after creation: id=${cluster?.id}, serverId=${cluster?.serverId}',
            );
          }
        } else {
          if (kDebugMode) {
            debugPrint(
              '  ✓ Found existing cluster: id=${cluster.id}, serverId=${cluster.serverId}',
            );
          }
        }
        clusterId = cluster!.id;
      } else {
        // Own or borrowed: a hub assigns onto one of the portal's clusters,
        // which is never created here (only the server branch above creates).
        final LACluster? cluster = placement.clusterById(sOrCId);
        if (cluster != null) {
          if (kDebugMode) {
            debugPrint('  🔍 Detected clusterId passed: ${cluster.name}');
          }
          serverId = cluster.serverId;
          clusterId = cluster.id;
        } else {
          if (kDebugMode) {
            debugPrint(
              '  ⚠ WARNING: Could not find server or cluster for: $sOrCId',
            );
          }
        }
      }
    }

    if (kDebugMode) {
      debugPrint('  📌 Final values: serverId=$serverId, clusterId=$clusterId');
    }

    HashSet<String> newServices = HashSet<String>();
    newServices.addAll(assignedServices);
    // In the same server nameindexer and biocache_cli
    newServices = _addSubServices(newServices);

    if (isServer) {
      serverServices[sOrCId] = newServices.toList();
    } else {
      // When assigning to cluster, ensure these services are NOT in the server's VM services
      // Also ensure docker services are never in clusterServices
      final List<String> servicesCleaned = newServices
          .where(
            (String service) =>
                service != dockerSwarm && service != dockerCompose,
          )
          .toList();

      if (clusterId != null) {
        if (kDebugMode)
          debugPrint(
            'Assigning to cluster: $clusterId services: $servicesCleaned',
          );
        clusterServices[clusterId] = servicesCleaned;
      }
    }

    final List<String> serviceIds = <String>[];
    if (assignedServices.contains(dockerSwarm)) {
      _addDockerClusterIfNotExists(
        serverId: serverId,
        // ignore: avoid_redundant_argument_values
        type: DeploymentType.dockerSwarm,
      );
    }
    if (assignedServices.contains(dockerCompose)) {
      _addDockerClusterIfNotExists(
        serverId: serverId,
        type: DeploymentType.dockerCompose,
      );
    }
    for (final String sN in newServices) {
      final LAService service = getService(sN);
      serviceIds.add(service.id);
      serviceDeploys.firstWhere(
        (LAServiceDeploy sD) =>
            sD.projectId == id &&
            sD.serverId == serverId &&
            sD.clusterId == clusterId &&
            sD.type == type &&
            sD.serviceId == service.id,
        orElse: () {
          final Map<String, String> versions = getServiceDefaultVersions(
            service,
            laReleases,
          );

          // Weakest source first, so that later ones override it.
          //
          // The version read from the imported inventory used to win over everything,
          // including a version picked in the UI. On a hybrid portal that silently
          // reverted the docker leg to whatever the VM leg had in [all:vars]: gbif-es
          // ended up deploying collectory 1.3.12 (no such Docker image) after the user
          // had selected 6.0.0. It is a seed for a project that has never been tuned
          // here, not a decision, so it goes first.
          bool versionFromInventory = false;
          if (softwareVersions != null) {
            final String? ansibleVar = LAServiceDesc.swToAnsibleVars[sN];
            if (ansibleVar != null) {
              final String? serviceVersion = softwareVersions[ansibleVar];
              if (serviceVersion != null) {
                versions[sN] = serviceVersion;
                versionFromInventory = true;
              }
            }
          }

          // Then what the same service already runs elsewhere in this project, a sticky
          // default and NOT a manual override for the purpose of Docker vs VM switching.
          bool versionSetManually = false;
          final String? existingVersion = getServiceDeployRelease(sN);
          if (existingVersion != null && existingVersion.isNotEmpty) {
            versions[sN] = existingVersion;
          } else if (selectedVersions.containsKey(sN)) {
            // Fallback to in-memory selected versions (for current session)
            versions[sN] = selectedVersions[sN]!;
            versionSetManually = true;
          }

          // Docker deploys need a tag that exists in Nexus, since an apt
          // version is not necessarily a published image: seed the newest one.
          // Only where the inventory said nothing, though -- it pins tags the
          // stack was tested with (the shipped sample keeps logger at the last
          // version the community branding supports), and 'newest' would walk
          // right past them.
          if (!versionSetManually &&
              !versionFromInventory &&
              type == DeploymentType.dockerCompose &&
              laReleases != null) {
            final String nexusKey = '${service.nameInt}_nexus';
            if (laReleases.containsKey(nexusKey)) {
              final String? latestNexus = laReleases[nexusKey]?.latest;
              if (latestNexus != null && latestNexus.isNotEmpty) {
                versions[sN] = latestNexus;
              }
            }
          }

          // Highest priority: a version explicitly picked in the UI this session.
          if (selectedVersions.containsKey(sN)) {
            versions[sN] = selectedVersions[sN]!;
          }
          final LAServiceDeploy newSd = LAServiceDeploy(
            projectId: id,
            serverId: serverId,
            clusterId: clusterId,
            type: type,
            serviceId: service.id,
            softwareVersions: versions,
          );
          serviceDeploys.add(newSd);
          return newSd;
        },
      );
    }

    // Remove previous deploys
    serviceDeploys.removeWhere(
      (LAServiceDeploy sD) =>
          sD.projectId == id &&
          sD.serverId == serverId &&
          sD.clusterId == clusterId &&
          sD.type == type &&
          !serviceIds.contains(sD.serviceId),
    );
  }

  void unAssign(LAServer server, String serviceName) {
    unAssignByType(server.id, DeploymentType.vm, serviceName);
  }

  void unAssignByType(
    String sIdOrCid,
    DeploymentType type,
    String serviceName,
  ) {
    final bool isServer = type == DeploymentType.vm;
    String? serverId = isServer ? sIdOrCid : null;
    String? clusterId = !isServer ? sIdOrCid : null;

    if (!isServer) {
      final LAServer? potentialServer = getServerById(sIdOrCid);
      if (potentialServer != null) {
        final LACluster? cluster = clusters.firstWhereOrNull(
          (LACluster c) => c.serverId == potentialServer.id && c.type == type,
        );
        clusterId = cluster?.id;
        serverId = potentialServer.id;
      } else {
        final LACluster? cluster = placement.clusterById(sIdOrCid);
        serverId = cluster?.serverId;
        clusterId = sIdOrCid;
      }
    }
    HashSet<String> servicesToDel = HashSet<String>();
    servicesToDel.add(serviceName);
    servicesToDel = _addSubServices(servicesToDel);

    // Also remove any service that lists this service as parent
    final List<LAServiceDesc> allServices = LAServiceDesc.list(false);
    for (final String sName in servicesToDel.toList()) {
      servicesToDel.addAll(
        allServices
            .where((LAServiceDesc s) => s.parentService?.toS() == sName)
            .map((LAServiceDesc s) => s.nameInt),
      );
    }
    if (isServer && serverServices[sIdOrCid] != null) {
      serverServices[sIdOrCid]?.removeWhere(
        (String c) => servicesToDel.contains(c),
      );
    }
    if (!isServer && clusterId != null && clusterServices[clusterId] != null) {
      clusterServices[clusterId]?.removeWhere(
        (String c) => servicesToDel.contains(c),
      );
    }
    for (final String sN in servicesToDel) {
      final LAService service = getService(sN);
      serviceDeploys.removeWhere(
        (LAServiceDeploy sD) =>
            sD.projectId == id &&
            sD.serverId == serverId &&
            sD.clusterId == clusterId &&
            sD.type == type &&
            sD.serviceId == service.id,
      );
    }
    if (serviceName == dockerSwarm || serviceName == dockerCompose) {
      final DeploymentType dType = serviceName == dockerSwarm
          ? DeploymentType.dockerSwarm
          : DeploymentType.dockerCompose;
      // Find all docker clusters of this type for this server
      final List<LACluster> dockerClusters = clusters
          .where((LACluster c) => c.serverId == sIdOrCid && c.type == dType)
          .toList();

      // For each cluster, remove all services and their deployments
      for (final LACluster cluster in dockerClusters) {
        // Get all services in this cluster
        final List<String>? servicesInCluster = clusterServices[cluster.id];
        if (servicesInCluster != null) {
          // Remove all service deployments for this cluster
          for (final String sNameInt in servicesInCluster) {
            // Find the service by name instead of using getService to avoid assertion
            final LAService? service = services.firstWhereOrNull(
              (LAService s) => s.nameInt == sNameInt,
            );
            if (service != null) {
              serviceDeploys.removeWhere(
                (LAServiceDeploy sD) =>
                    sD.projectId == id &&
                    sD.clusterId == cluster.id &&
                    sD.type == dType &&
                    sD.serviceId == service.id,
              );
            }
          }
        }
      }

      // Remove the clusters
      clusters.removeWhere(
        (LACluster c) => c.serverId == sIdOrCid && c.type == dType,
      );
      // Remove cluster services
      clusterServices.removeWhere(
        (String key, List<String> value) => placement.clusterById(key) == null,
      );
    }
  }

  /// Where each service of this project resolves to (own rows, plus the
  /// portal's clusters and carriers for a hub). See [LAPlacement].
  LAPlacement get placement => LAPlacement(this);

  /// True when a docker-compose cluster exists AND a machine carries it.
  /// Distinct from [hasAnyServerWithDockerCompose], which only looks at the
  /// docker_compose service's serviceDeploys rows.
  bool hasComposeCarrierHost() => placement.composeClusters.any(
    (LACluster c) => placement.carrierOf(c) != null,
  );

  /// Defensive check for a hub's compose placement: living-atlases/la-docker-compose#14
  /// lifted both fase-1 constraints (a hub may now spread its compose-placed
  /// services across several of the portal's hosts, and a host does not need
  /// to also run the portal's own copy of the service placed there), so the
  /// user picks where each hub service runs exactly like on the portal
  /// itself. What remains here just catches a placement pointing at a
  /// cluster that isn't one of the portal's anymore (e.g. the portal deleted
  /// it after the hub was placed on it) -- [assignByType] never creates such
  /// a reference on its own. Empty when the hub places nothing on compose.
  List<String> hubComposePlacementErrors() {
    if (!isHub || parent == null) {
      return <String>[];
    }
    final List<String> errors = <String>[];
    for (final MapEntry<String, List<String>> e in clusterServices.entries) {
      if (e.value.isEmpty) {
        continue;
      }
      if (placement.clusterById(e.key) == null) {
        errors.add(
          '$shortName places services on a cluster the portal no longer has '
          '(${e.value.join(', ')}): reassign them.',
        );
      }
    }
    return errors;
  }

  bool isDockerClusterConfigured() {
    // A hub owns no cluster and does not even list the docker_compose
    // service: the portal's clusters are the ones it can be placed on.
    if (isHub) {
      return parent?.isDockerClusterConfigured() ?? false;
    }
    return isDockerEnabled &&
        (getServiceDeploysForSomeService(dockerSwarm).isNotEmpty ||
            getServiceDeploysForSomeService(dockerCompose).isNotEmpty ||
            clusters.any(
              (LACluster c) =>
                  c.type == DeploymentType.dockerCompose ||
                  c.type == DeploymentType.dockerSwarm,
            ));
  }

  bool isServiceInDockerCompose(String serviceNameInt) {
    if (!getService(serviceNameInt).use) {
      return false;
    }
    return placement.clusters.any(
      (LACluster c) =>
          c.type == DeploymentType.dockerCompose &&
          (clusterServices[c.id]?.contains(serviceNameInt) ?? false),
    );
  }

  static HashSet<String> _addSubServices(HashSet<String> newServices) {
    // In the same server nameindexer and biocache_cli
    if (newServices.contains(biocacheBackend)) {
      newServices.add(nameindexer);
      newServices.add(biocacheCli);
    }
    if (newServices.contains(cas)) {
      newServices.add(userdetails);
      newServices.add(apikey);
      newServices.add(casManagement);
    }
    if (newServices.contains(spatial)) {
      newServices.add(spatialService);
      newServices.add(geoserver);
    }
    if (newServices.contains(pipelines)) {
      newServices.add(spark);
      newServices.add(hadoop);
      // airflow overlay rides along with pipelines (docker-compose); its `use`
      // flag (default false) gates whether it's actually deployed.
      newServices.add(airflow);
      // namematching, and sensitive-data-service
    }
    return newServices;
  }

  List<LAServiceDeploy> getServiceDeploysForSomeService(String serviceNameInt) {
    final List<LAServiceDeploy> sds = <LAServiceDeploy>[];
    final List<LAService> serviceSubset = services
        .where((LAService s) => s.nameInt == serviceNameInt)
        .toList();
    for (final LAService s in serviceSubset) {
      sds.addAll(
        serviceDeploys
            .where(
              (LAServiceDeploy sD) =>
                  sD.projectId == id && sD.serviceId == s.id,
            )
            .toList(),
      );
    }
    return sds;
  }

  void setServiceDeployRelease(String serviceName, String release) {
    final List<LAServiceDeploy> serviceDeploysForName =
        getServiceDeploysForSomeService(serviceName);
    if (!kReleaseMode) {
      if (kDebugMode) {
        debugPrint(
          'Setting ${serviceDeploysForName.length} service deploys for service $serviceName and release $release',
        );
      }
    }
    // Save the selected version persistently so it's preserved on reassignment
    selectedVersions[serviceName] = release;

    for (final LAServiceDeploy sd in serviceDeploysForName) {
      sd.softwareVersions[serviceName] = release;
    }
  }

  // Retrieve first sd with some software version setted for some serviceName
  String? getServiceDeployRelease(String serviceName) {
    String? version;
    for (final LAServiceDeploy sd in serviceDeploys) {
      version = sd.softwareVersions[serviceName];
      if (version != null) {
        return version;
      }
    }
    return version;
  }

  // Each serviceDeploy has a Map of software/versions
  // This list can differ from the runtime version of that software depending on
  // the portal status of deployment:
  // 1) at creation time
  // 2) prior to update a service
  // 3) after a deploy/update a service
  Map<String, String> getServiceDeployReleases([bool onlyDocker = false]) {
    final Map<String, String> versions = <String, String>{};
    for (final LAServiceDeploy sd in serviceDeploys.where(
      (LAServiceDeploy sd) =>
          (onlyDocker &&
              (sd.type == DeploymentType.dockerSwarm ||
                  sd.type == DeploymentType.dockerCompose)) ||
          !onlyDocker,
    )) {
      versions.addAll(sd.softwareVersions);
    }
    return versions;
  }

  /// The software every deploy of which is a docker-compose one: what
  /// la-docker-compose alone configures. A software that also has a VM deploy
  /// is left out, since ala-install configures that one.
  Set<String> get composeOnlySoftware {
    final Set<String> compose = <String>{};
    final Set<String> other = <String>{};
    for (final LAServiceDeploy sd in serviceDeploys) {
      (sd.type == DeploymentType.dockerCompose ? compose : other).addAll(
        sd.softwareVersions.keys,
      );
    }
    return compose.difference(other);
  }

  void delete(LAServer serverToDelete) {
    serverServices.remove(serverToDelete.id);
    serviceDeploys = serviceDeploys
        .where((LAServiceDeploy sd) => sd.serverId != serverToDelete.id)
        .toList();
    servers = servers.where((LAServer s) => s.id != serverToDelete.id).toList();
    // Remove serviceDeploy inconsistencies (a hub's compose deploys carry the
    // portal's carrier host as serverId: those resolve through placement).
    serviceDeploys.removeWhere(
      (LAServiceDeploy sd) => placement.serverById(sd.serverId) == null,
    );
    // Remove server from others gateways
    final String deletedId = serverToDelete.id;
    for (final LAServer s in servers) {
      if (s.gateways.contains(deletedId)) {
        s.gateways.remove(deletedId);
        upsertServer(s);
      }
    }
    if (!isDockerClusterConfigured()) {
      clusters.clear();
    }
    validateCreation();
  }

  void deleteCluster(LACluster clusterToDelete) {
    if (!kReleaseMode) {
      debugPrint(
        '🗑️ Deleting cluster: ${clusterToDelete.name} (${clusterToDelete.id})',
      );
    }

    final DeploymentType clusterType = clusterToDelete.type;

    // 1. Unassign all services assigned to this cluster first
    final List<String> servicesInCluster = List<String>.from(
      getClusterServices(clusterId: clusterToDelete.id),
    );
    for (final String sName in servicesInCluster) {
      unAssignByType(clusterToDelete.id, clusterType, sName);
    }
    // A borrowed cluster is the portal's: the hub only steps off it.
    if (placement.isBorrowed(clusterToDelete)) {
      clusterServices.remove(clusterToDelete.id);
      validateCreation();
      return;
    }
    // The portal's own cluster may carry hub services; those hubs step off it.
    for (final LAProject hub in hubs) {
      final List<String> hubServices = List<String>.from(
        hub.getClusterServices(clusterId: clusterToDelete.id),
      );
      for (final String sName in hubServices) {
        hub.unAssignByType(clusterToDelete.id, clusterType, sName);
      }
      hub.clusterServices.remove(clusterToDelete.id);
    }

    // 2. Unassign the managing docker service from the server
    if (clusterToDelete.serverId != null) {
      final String dockerServiceName = clusterType == DeploymentType.dockerSwarm
          ? dockerSwarm
          : dockerCompose;

      if (!kReleaseMode) {
        debugPrint('   ✓ Unassigning $dockerServiceName from server');
      }

      unAssignByType(
        clusterToDelete.serverId!,
        DeploymentType.vm,
        dockerServiceName,
      );
    }

    // 3. Final cleanup of the cluster itself (safety check if not already removed by unAssignByType)
    clusterServices.remove(clusterToDelete.id);
    clusters.removeWhere((LACluster c) => c.id == clusterToDelete.id);

    // Only this cluster's deploy rows. Older projects keep rows pointing at
    // clusters deleted long ago, and they still decide where names resolve:
    // they are not this cluster's to drop.
    serviceDeploys.removeWhere(
      (LAServiceDeploy sd) => sd.clusterId == clusterToDelete.id,
    );

    validateCreation();
  }

  String additionalVariablesDecoded() {
    return additionalVariables.isNotEmpty
        ? utf8.decode(base64.decode(additionalVariables))
        : '';
  }

  /// The hosts the generator gets for [serviceName]. Its hub inventory takes one
  /// host per service, so a hub tried on a compose host while it still runs on
  /// its VM deploys from the compose host; [getHostnames] keeps both, for what
  /// resolves the name.
  List<String> _generatorHostnames(String serviceName) {
    final List<String> compose = <String>[
      if (isHub)
        for (final LACluster c in placement.composeClusters)
          if (clusterServices[c.id]?.contains(serviceName) ?? false)
            ?placement.carrierOf(c)?.name,
    ];
    return compose.isNotEmpty ? compose : getHostnames(serviceName);
  }

  List<String> getHostnames(String serviceName) {
    final Set<String> hostnames = <String>{};

    serverServices.forEach((String id, List<String> serviceNames) {
      for (final String currentService in serviceNames) {
        if (serviceName == currentService) {
          final LAServer? server = servers.firstWhereOrNull(
            (LAServer s) => s.id == id,
          );
          if (server != null) {
            hostnames.add(server.name);
          }
        }
      }
    });

    clusterServices.forEach((String id, List<String> serviceNames) {
      if (kDebugMode && serviceName == 'solr')
        debugPrint('Checking cluster $id services: $serviceNames');
      if (serviceNames.contains(serviceName)) {
        final LACluster? cluster = placement.clusterById(id);
        if (cluster != null) {
          if (kDebugMode && serviceName == 'solr')
            debugPrint(
              'Cluster found: ${cluster.id}, type: ${cluster.type}, serverId: ${cluster.serverId}',
            );
          if (cluster.type == DeploymentType.dockerCompose) {
            final LAServer? server = placement.carrierOf(cluster);
            if (server != null) {
              if (kDebugMode && serviceName == 'solr')
                debugPrint('Server found: ${server.name} (id: ${server.id})');
              hostnames.add(server.name);
            } else {
              if (kDebugMode && serviceName == 'solr')
                debugPrint(
                  'Server NOT found for cluster ${cluster.id} (serverId: ${cluster.serverId})',
                );
            }
          } else if (cluster.type == DeploymentType.dockerSwarm) {
            final List<String> swarmHosts =
                getServiceDeploysForSomeService(dockerSwarm)
                    .map(
                      (LAServiceDeploy sd) => servers
                          .firstWhereOrNull((LAServer s) => s.id == sd.serverId)
                          ?.name,
                    )
                    .nonNulls
                    .toList();
            hostnames.addAll(swarmHosts);
          }
        }
      }
    });
    if (kDebugMode && serviceName == 'solr')
      debugPrint('getHostnames($serviceName) returning: $hostnames');
    return hostnames.toList();
  }

  String get etcHostsVar {
    final List<String> etcHostLines = <String>[];
    final LAProject p = isHub ? parent! : this;
    final List<LAProject> projects = <LAProject>[p, ...p.hubs];
    for (final LAProject current in projects) {
      current.serversWithServices().forEach((LAServer server) {
        final String hostnames = current
            .getServerServicesFull(id: server.id, type: DeploymentType.vm)
            .where((LAService s) {
              final LAServiceDesc desc = LAServiceDesc.get(s.nameInt);
              return !desc.withoutUrl &&
                  !LAServiceDesc.subServices.contains(s.nameInt) &&
                  s.nameInt != biocacheBackend &&
                  s.nameInt != pipelines;
            })
            .map((LAService s) => s.url(current.domain))
            .toSet() // to remove dups
            .toList()
            .join(' ');
        etcHostLines.add('      ${server.ip} ${server.name} $hostnames');
      });
    }
    final String etcHost = etcHostLines.join('\n');
    return etcHost;
  }

  String get hostnames {
    final List<String> hostList = <String>[];
    serversWithServices().forEach(
      (LAServer server) => hostList.add(server.name),
    );
    return hostList.join(', ');
  }

  String get sshKeysInUse {
    final List<String> sshKeysInUseList = <String>[];
    serversWithServices().forEach((LAServer server) {
      if (server.sshKey != null) {
        sshKeysInUseList.add("'~/.ssh/${server.sshKey!.name}.pub'");
      }
    });
    // toSet.toList to remove dups
    return sshKeysInUseList.toSet().toList().join(', ');
  }

  bool servicesInDifferentServers(String serviceA, String serviceB) {
    final List<String> serviceAHosts = getHostnames(serviceA);
    final List<String> serviceBHosts = getHostnames(serviceB);
    final List<String> common = List<String>.from(serviceAHosts);
    common.removeWhere((String item) => serviceBHosts.contains(item));
    return const ListEquality<String>().equals(common, serviceAHosts);
  }

  void setMap(LatLng firstPoint, LatLng sndPoint, double zoom) {
    mapBoundsFstPoint = LALatLng.from(
      firstPoint.latitude,
      firstPoint.longitude,
    );
    mapBoundsSndPoint = LALatLng.from(sndPoint.latitude, sndPoint.longitude);
    mapZoom = zoom;
  }

  void serviceInUse(String serviceNameInt, bool use) {
    final LAService service = getService(serviceNameInt);
    service.use = use;
    updateService(service);

    final List<LAServiceDesc> childServices = LAServiceDesc.childServices(
      serviceNameInt,
    );

    final Iterable<LAServiceDesc> depends = LAServiceDesc.list(isHub).where(
      (LAServiceDesc curSer) =>
          curSer.depends != null && curSer.depends!.toS() == serviceNameInt,
    );
    if (!use) {
      // Remove
      serverServices.forEach((String id, List<String> services) {
        services.remove(serviceNameInt);
      });
      clusterServices.forEach((String id, List<String> services) {
        services.remove(serviceNameInt);
      });
      serviceDeploys.removeWhere(
        (LAServiceDeploy sd) =>
            sd.projectId == id && sd.serviceId == service.id,
      );
      // Disable dependents
      for (final LAServiceDesc serviceDesc in depends) {
        serviceInUse(serviceDesc.nameInt, use);
      }
    } else {
      for (final LAServiceDesc serviceDesc in depends) {
        if (!serviceDesc.optional) {
          serviceInUse(serviceDesc.nameInt, use);
        }
      }
    }
    for (final LAServiceDesc child in childServices) {
      serviceInUse(child.nameInt, use);
    }
  }

  // In Hubs we use the portal etcHost
  /// Generates the configuration JSON for ansible/yeoman templates.
  ///
  /// For hub projects, this inherits service configuration from the parent.
  /// The [skipHubProcessing] parameter prevents infinite recursion when a hub
  /// calls parent.toGeneratorJson() to obtain inherited values.
  Map<String, dynamic> toGeneratorJson({
    String? etcHosts,
    bool skipHubProcessing = false,
  }) {
    // Warn: new vars should be added also to transform.js map in backend
    final Map<String, dynamic> conf = <String, dynamic>{
      'LA_id': id,
      'LA_pkg_name': dirName,
      'LA_project_name': longName,
      'LA_project_shortname': shortName,
      'LA_domain': domain,
      'LA_enable_ssl': useSSL,
      'LA_use_git': true,
      'LA_theme': theme,
      'LA_etc_hosts': etcHosts ?? etcHostsVar,
      'LA_ssh_keys': sshKeysInUse,
      'LA_hostnames': hostnames,
      'LA_generate_branding': true,
      'LA_is_hub': isHub,
    };
    conf.addAll(MapUtils.toInvVariables(mapBoundsFstPoint, mapBoundsSndPoint));

    // pipelines vars
    if (!isHub) {
      final LAServer? masterServer = getPipelinesMaster();
      if (masterServer != null && masterServer.sshKey != null) {
        masterPipelinesServer = masterServer;
        conf['${LAVariable.varInvPrefix}pipelines_ssh_key'] =
            masterServer.sshKey!.name;
      }
    }

    final List<String> ips = List<String>.empty(growable: true);
    serversWithServices().forEach((LAServer server) => ips.add(server.ip));
    conf['LA_server_ips'] = ips.join(',');

    if (additionalVariables != '') {
      conf['LA_additionalVariables'] = additionalVariables;
    }

    // Default values (from api/libs/transform.js)
    conf['LA_use_git'] = true;
    // A hub that reuses the portal's branding must not have a branding workspace
    // scaffolded for it: the generator would create <hub>-branding/ and the
    // deploy would then be pointed at a source nobody maintains.
    conf['LA_generate_branding'] = !isHub || getService(branding).use;

    // Variable Mappings (Mapping generic variables to specific keys expected by generator)
    // Inspect variables list if possible, or force known mappings based on potential presence in `conf`?
    // Since variables might end up in `additionalVariables` string or similar,
    // or generated into Ansible vars elsewhere.
    // However, the generator expects these keys at the TOP LEVEL of yo-rc.json.

    // We need to fetch these specific variables from the project's variable list and map them.
    // Assuming we can access `variables` list.
    for (final LAVariable variable in variables) {
      String? mappedKey;

      if (variable.nameInt == 'enable_data_quality')
        mappedKey = 'LA_enable_data_quality';
      else if (variable.nameInt == 'enable_events')
        mappedKey = 'LA_enable_events';
      else if (variable.nameInt == 'pipelines_jenkins_use')
        mappedKey = 'LA_use_pipelines_jenkins';
      // Handle standard LA_variable_ mappings (L163+ in transform.js)
      // transform.js maps LA_variable_ansible_user -> LA_variable_ansible_user (Identity)
      // So if our variable name is 'ansible_user', we need to emit 'LA_variable_ansible_user'
      else {
        // Default mapping for all other variables: LA_variable_<name>
        mappedKey = 'LA_variable_${variable.nameInt}';
      }

      if (mappedKey != null) {
        conf[mappedKey] = variable.value;
      }
    }

    // The generator reads this one as a top level key (it drives both the
    // `branding_as_home` inventory setting and the `branding_home_url` line), not
    // from the LA_variable_* namespace, hence the explicit mapping here.
    // Emitted unconditionally, and not only when already stored: projects created
    // before this variable existed have nothing in `variables`, and we want their
    // generated inventory to state the decision explicitly instead of relying on
    // the implicit `default(true)` of the Ansible role. getVariableValue() falls
    // back to the descriptor default (true), so their behaviour does not change.
    conf['LA_branding_as_home'] = getVariableValue('branding_as_home');

    if (isDockerClusterConfigured()) {
      final Object? brandingSource = getVariableValue('branding_source');
      if (brandingSource != null && brandingSource is String) {
        conf['LA_variable_branding_source'] = brandingSource;
        if (brandingSource.endsWith('.git') ||
            brandingSource.startsWith('http') ||
            brandingSource.startsWith('git@')) {
          conf['LA_variable_branding_build_source'] = 'git';
        } else {
          conf['LA_variable_branding_build_source'] = 'local';
        }
      }
    }

    for (final LAService service in services) {
      if (service.nameInt == 'docker_compose' ||
          service.nameInt == 'docker_swarm') {
        continue;
      }

      final bool useIt = service.use;

      // Mappings based on api/libs/transform.js
      String keyName = service.nameInt;
      if (keyName == 'cas') {
        keyName = 'CAS';
      }
      if (keyName == 'biocache_backend') {
        keyName = 'biocache_store';
      }
      // transform.js: LA_use_ala_bie: "LA_use_species"
      if (keyName == 'ala_bie') {
        keyName = 'species';
      }
      // LA_use_species_lists remains LA_use_species_lists in transform.js map

      conf['LA_use_$keyName'] = useIt;

      String hostnameKey = 'LA_${service.nameInt}_hostname';
      String subdomainKey = 'LA_${service.nameInt}_uses_subdomain';
      String urlKey = 'LA_${service.nameInt}_url';
      String pathKey = 'LA_${service.nameInt}_path';

      if (service.nameInt == 'species_lists') {
        hostnameKey = 'LA_lists_hostname';
        subdomainKey = 'LA_lists_uses_subdomain';
        urlKey = 'LA_lists_url';
        pathKey = 'LA_lists_path';
      }

      conf[subdomainKey] = service.usesSubdomain;
      conf[hostnameKey] = _generatorHostnames(service.nameInt).join(', ');

      conf[urlKey] = service.url(domain);
      conf[pathKey] = service.path;
    }
    // Docker related vars
    if (isDockerClusterConfigured()) {
      final Map<String, dynamic> nginxDockerInternalAliasesByHost =
          <String, dynamic>{};

      // The hubs' hostnames belong here too, exactly like the extra-hosts loop
      // further down already does it. Left out, a hub hostname is not an nginx
      // alias, so the hub's own JVM resolves it through public DNS from inside the
      // stack and its wait-for-branding gate polls the public IP.
      final LAProject aliasRoot = isHub ? parent! : this;
      for (final LAProject current in <LAProject>[
        aliasRoot,
        ...aliasRoot.hubs,
      ]) {
        // `current` stays the owner of the domain and the services; the
        // cluster and its carrier resolve through its placement, which for a
        // hub reaches the portal's clusters.
        for (final LACluster cluster in current.placement.clusters) {
          if (cluster.type == DeploymentType.dockerSwarm ||
              cluster.type == DeploymentType.dockerCompose) {
            final LAServer? server = current.placement.carrierOf(cluster);
            if (server != null) {
              final List<String> serviceNames =
                  current.clusterServices[cluster.id] ?? <String>[];
              for (final String sN in serviceNames) {
                final LAService service = current.getService(sN);
                if (service.use) {
                  final LAServiceDesc desc = LAServiceDesc.get(sN);
                  if (!desc.withoutUrl && !desc.isSubService) {
                    nginxDockerInternalAliasesByHost.putIfAbsent(
                      server.name,
                      () => <String>[],
                    );
                    final String url = service.url(current.domain);
                    if (!(nginxDockerInternalAliasesByHost[server.name]!
                            as List<String>)
                        .contains(url)) {
                      (nginxDockerInternalAliasesByHost[server.name]!
                              as List<String>)
                          .add(url);
                    }
                  }
                }
              }
            }
          }
        }
      }

      // Also check serviceDeploys for any stray docker-type assignments NOT in clusters
      for (final LAService service in services) {
        if (service.use) {
          final List<LAServiceDeploy> deploys = getServiceDeploysForSomeService(
            service.nameInt,
          );
          for (final LAServiceDeploy sd in deploys) {
            if (sd.type == DeploymentType.dockerSwarm ||
                sd.type == DeploymentType.dockerCompose) {
              final LAServer? server = placement.serverById(sd.serverId);
              if (server != null) {
                final LAServiceDesc desc = LAServiceDesc.get(service.nameInt);
                if (!desc.withoutUrl && !desc.isSubService) {
                  nginxDockerInternalAliasesByHost.putIfAbsent(
                    server.name,
                    () => <String>[],
                  );
                  final String url = service.url(domain);
                  if (!(nginxDockerInternalAliasesByHost[server.name]!
                          as List<String>)
                      .contains(url)) {
                    (nginxDockerInternalAliasesByHost[server.name]!
                            as List<String>)
                        .add(url);
                  }
                }
              }
            }
          }
        }
      }

      final List<String> sortedKeys =
          nginxDockerInternalAliasesByHost.keys.toList()..sort();
      final Map<String, dynamic> sortedNginxAliases = <String, dynamic>{};
      for (final String key in sortedKeys) {
        final List<String> urls =
            nginxDockerInternalAliasesByHost[key] as List<String>;
        urls.sort();
        sortedNginxAliases[key] = urls;
      }

      conf['LA_nginx_docker_internal_aliases_by_host'] = sortedNginxAliases;

      // LA_docker_solr_hosts should contain only hosts where solr/solrcloud is running
      List<String> realSolrHosts;
      if (getServiceDeploysForSomeService(solrcloud).isNotEmpty) {
        realSolrHosts = getHostnames(solrcloud);
      } else {
        realSolrHosts = getHostnames(solr);
      }

      // If no explicit solr assignment, and we are using docker swarn/compose,
      // maybe we should fallback or keep empty.
      // Keeping empty is safer if we want to reflect "where solr is".
      // But if user didn't assign solr yet, existing logic added all docker servers.
      // However, if solr is not assigned, 'solr_hosts' count will be 0 in ansible, which is fine?

      // Fallback for backward compatibility or default behavior if services not assigned but 'LA_use_solrcloud' is true?
      if (realSolrHosts.isEmpty && (conf['LA_use_solrcloud'] == true)) {
        // If solrcloud is enabled but not assigned, likely a misconfiguration or early state.
        // We do not fallback to all servers.
      }

      conf['LA_docker_solr_hosts'] = realSolrHosts.toSet().toList()..sort();

      // Docker Swarm specific variables
      final List<LAServiceDeploy> dockerSwarmDeploys =
          getServiceDeploysForSomeService(dockerSwarm);
      if (dockerSwarmDeploys.isNotEmpty) {
        conf['LA_use_docker_swarm'] = true;
        final List<String> swarmHosts = dockerSwarmDeploys
            .map(
              (LAServiceDeploy sd) => servers
                  .firstWhereOrNull((LAServer s) => s.id == sd.serverId)
                  ?.name,
            )
            .nonNulls
            .toList();
        swarmHosts.sort();
        conf['LA_docker_swarm_hostname'] = swarmHosts.join(', ');
      }

      // Docker Compose specific variables
      // Iterate clusters to find docker compose usage
      final List<String> composeHosts = <String>[];
      bool anyServiceInDockerCompose = false;

      // A hub places its services on its portal's compose hosts, and one host may
      // carry nothing but a hub: it still has to be in [docker_compose].
      for (final LACluster cluster in placement.composeClusters) {
        if (<LAProject>[this, ...hubs].any(
          (LAProject p) => p.clusterServices[cluster.id]?.isNotEmpty ?? false,
        )) {
          anyServiceInDockerCompose = true;
          final LAServer? s = placement.carrierOf(cluster);
          if (s != null) {
            composeHosts.add(s.name);
          }
        }
      }

      if (anyServiceInDockerCompose) {
        conf['LA_use_docker_compose'] = true;
        composeHosts.sort();
        conf['LA_docker_compose_hostname'] = composeHosts.toSet().toList().join(
          ', ',
        );
      }

      // Docker Compose extra hosts for resolution of other VMs/servies
      final Map<String, dynamic> dockerExtraHostsByHost = <String, dynamic>{};
      final LAProject proj = isHub ? parent! : this;
      final List<LAProject> projects = <LAProject>[proj, ...proj.hubs];

      // Stage of each compose host, by server name. A hub places its services on
      // its portal's compose hosts, so the portal's placement answers for both.
      final Map<String, ClusterStage> composeStageByHost =
          <String, ClusterStage>{};
      for (final LACluster c in proj.placement.composeClusters) {
        final LAServer? carrier = proj.placement.carrierOf(c);
        if (carrier != null) {
          composeStageByHost[carrier.name] = c.stage;
        }
      }

      for (final LAServer server in servers) {
        final bool isCompose = clusters.any(
          (LACluster c) =>
              c.serverId == server.id && c.type == DeploymentType.dockerCompose,
        );
        if (isCompose) {
          // Hostnames this server's own nginx answers for. They must never reach
          // extra_hosts: a container reads /etc/hosts before docker's embedded DNS,
          // so an extra_hosts entry silently kills the network alias.
          //
          // The loop below walks every *other* server and maps its services' URLs to
          // that server's IP — right for a genuine cross-host service, wrong when this
          // stack already serves the same name. It bites in mixed VM + docker-compose
          // projects, i.e. any migration still in flight: on gbif.es the retired 2021
          // VM still held registros-ws.gbif.es and datos-sensibles.gbif.es, so every
          // container on the new cluster resolved them to a decommissioned machine.
          // Gatus then spent months reporting the old VM's health as the new cluster's.
          //
          // Local wins.
          final Set<String> servedLocally = Set<String>.from(
            (nginxDockerInternalAliasesByHost[server.name] as List<String>?) ??
                const <String>[],
          );
          // Stack wins. A name another compose host of this stack serves is never
          // mapped to a VM as well: docker keeps the first /etc/hosts line for a name,
          // so with the VM listed too the container lands wherever the sort puts it.
          // On gbif.es datos-sensibles.gbif.es runs in docker only on node 3, and
          // nodes 1 and 2 sent it to one of six VMs still carrying the old SDS.
          //
          // Stages split the stack. A production host must never reach a name only
          // staging serves: staging holds services still empty or being tried, and
          // the data stays on the VM until the cutover. On gbif.es the production
          // spatial host resolved colecciones and listas to empty docker copies.
          // Staging sees everything, as before, so it can be tried against prod.
          final bool productionHost =
              (composeStageByHost[server.name] ?? ClusterStage.production) ==
              ClusterStage.production;
          bool hiddenStage(ClusterStage stage) =>
              productionHost && stage == ClusterStage.staging;
          final Set<String> servedByStack = <String>{
            for (final MapEntry<String, dynamic> e
                in nginxDockerInternalAliasesByHost.entries)
              if (!hiddenStage(
                composeStageByHost[e.key] ?? ClusterStage.production,
              ))
                ...(e.value as List<String>),
          };
          final Set<String> extraHosts = <String>{};
          for (final LAProject current in projects) {
            for (final LAServer otherServer in current.servers) {
              if (otherServer.id == server.id && current.id == id) {
                continue;
              }

              final Set<String> hns = <String>{};

              // Physical host name
              hns.add(otherServer.name);

              // Helper function to gather URLs from a list of services
              void addUrlsForServices(List<LAService> servicesList) {
                hns.addAll(
                  servicesList
                      .where((LAService s) {
                        final LAServiceDesc desc = LAServiceDesc.get(s.nameInt);
                        return !desc.withoutUrl &&
                            !desc.isSubService &&
                            s.nameInt != biocacheBackend &&
                            s.nameInt != pipelines;
                      })
                      .expand((LAService s) => s.url(current.domain).split(' '))
                      .where(
                        (String url) =>
                            url.isNotEmpty &&
                            url != 'docker' &&
                            url != 'compose' &&
                            url != 'common' &&
                            !url.startsWith('compose.'),
                      ),
                );
              }

              // 1. VM Services
              addUrlsForServices(
                current.getServerServicesFull(
                  id: otherServer.id,
                  type: DeploymentType.vm,
                ),
              );

              // 2. Cluster Services (Docker Compose, Swarm, etc), a hub's on
              // the portal's clusters included.
              final List<LACluster> otherClusters = current.placement.clusters
                  .where((LACluster c) => c.serverId == otherServer.id)
                  .toList();
              for (final LACluster cluster in otherClusters) {
                if (hiddenStage(cluster.stage)) {
                  continue;
                }
                addUrlsForServices(
                  current.getServerServicesFull(
                    id: cluster.id,
                    type: cluster.type,
                  ),
                );
              }

              final bool otherIsStack = nginxDockerInternalAliasesByHost
                  .containsKey(otherServer.name);
              for (final String hn in hns) {
                final bool shadowed =
                    servedLocally.contains(hn) ||
                    (!otherIsStack && servedByStack.contains(hn));
                if (hn.isNotEmpty && !shadowed) {
                  extraHosts.add('$hn:${otherServer.ip}');
                }
              }
            }
          }
          if (extraHosts.isNotEmpty) {
            dockerExtraHostsByHost[server.name] = extraHosts.toList()..sort();
          }
        }
      }
      if (dockerExtraHostsByHost.isNotEmpty) {
        final List<String> extraHostsKeys = dockerExtraHostsByHost.keys.toList()
          ..sort();
        final Map<String, dynamic> sortedExtraHosts = <String, dynamic>{};
        for (final String key in extraHostsKeys) {
          sortedExtraHosts[key] = dockerExtraHostsByHost[key];
        }
        conf['LA_docker_extra_hosts_by_host'] = sortedExtraHosts;
      }
      // Only once a stage is in use, so a portal without one generates the same
      // configuration as before.
      if (composeStageByHost.values.contains(ClusterStage.staging)) {
        final List<String> stageHosts = composeStageByHost.keys.toList()
          ..sort();
        conf['LA_docker_stage_by_host'] = <String, String>{
          for (final String h in stageHosts) h: composeStageByHost[h]!.name,
        };
      }
    }

    // Release versions
    final Map<String, List<dynamic>> swVersions = <String, List<dynamic>>{};

    // Single place that records a version, so the two sources below cannot drift
    // apart on the collectory side-effect.
    void recordSwVersion(String sw, String value) {
      swVersions[sw] = <dynamic>[LAServiceDesc.swToAnsibleVars[sw], value];
      if (sw == 'collectory') {
        conf['LA_collectory_version_ge_3'] = vc('>= 3.0.0').allows(v(value));
      }
    }

    for (final LAServiceDeploy sd in serviceDeploys) {
      sd.softwareVersions.forEach((String sw, String value) {
        if (LAServiceDesc.swToAnsibleVars[sw] != null &&
            value.isNotEmpty &&
            value != 'null') {
          // LAServer server = servers.firstWhere((s) => s.id == sd.serverId);
          recordSwVersion(sw, value);
        } else {
          debugPrint(
            'Not included $sw because value is not empty: ${value.isNotEmpty} and "${LAServiceDesc.swToAnsibleVars[sw]}" ${LAServiceDesc.swToAnsibleVars[sw] != null}',
          );
        }
      });
    }

    // Gap filler for a service in use whose version no serviceDeploy carries.
    //
    // Assigning a service to a server or cluster is what creates its serviceDeploy,
    // so in the normal flow the loop above already covered everything and this is a
    // no-op. It matters for a project whose serviceDeploys did not survive
    // persistence: setServiceDeployRelease always writes selectedVersions, but can
    // only write softwareVersions when a matching deploy exists, and nothing rebuilds
    // that direction — _rebuildEmptyClusterServices goes the other way (deploys ->
    // clusterServices) and only when the cluster is empty. The version was then
    // dropped from the generated inventory without a word, which is how
    // pipelines_version can go missing while every other *_version is emitted.
    //
    // Strictly a fallback: it skips anything already resolved above, so it can never
    // override a version that came from a deploy or from the imported inventory.
    selectedVersions.forEach((String sw, String value) {
      if (swVersions.containsKey(sw) ||
          LAServiceDesc.swToAnsibleVars[sw] == null ||
          value.isEmpty ||
          value == 'null') {
        return;
      }
      // getService asserts in dev builds when the name is not part of this
      // project's service list, so check membership before asking.
      if (!LAServiceDesc.listS(isHub).contains(sw) || !getService(sw).use) {
        return;
      }
      recordSwVersion(sw, value);
    });

    final List<List<dynamic>> swVersionsList = swVersions.values.toList();
    swVersionsList.sort(
      (List<dynamic> a, List<dynamic> b) =>
          compareAsciiUpperCase(a[0] as String, b[0] as String),
    );

    conf['LA_software_versions'] = swVersionsList;

    LAVariableDesc.map.keys.forEach(getVariableValue);

    for (final LAVariable variable in variables) {
      conf['${LAVariable.varInvPrefix}${variable.nameInt}'] = variable.value;
    }

    // Hubs
    if (hubs.isNotEmpty && !skipHubProcessing) {
      final List<Map<String, dynamic>> hubsConf = <Map<String, dynamic>>[];
      for (final LAProject hub in hubs) {
        hubsConf.add(
          hub.toGeneratorJson(etcHosts: conf['LA_etc_hosts'] as String?),
        );
      }
      conf['LA_hubs'] = hubsConf;
    }
    // Calculate global nginx fast mode
    // Fast mode applies if all active web services (except CAS) are using subdomains.
    final bool allSubdomains = services
        .where((LAService s) {
          if (!s.use) {
            return false;
          }
          if (s.nameInt == 'cas') {
            return false;
          }
          if (s.nameInt == 'docker_compose' || s.nameInt == 'docker_swarm') {
            return false;
          }
          final LAServiceDesc desc = LAServiceDesc.get(s.nameInt);
          if (desc.withoutUrl) {
            return false;
          }
          return true;
        })
        .every((LAService s) => s.usesSubdomain);

    conf['LA_nginx_vhost_fast_mode'] = allSubdomains;

    // Hub inheritance: inherit service variables from parent
    if (isHub && parent != null) {
      final Map<String, dynamic> parentConf = parent!.toGeneratorJson(
        skipHubProcessing: true,
      );

      // Iterate over all services actually configured in the parent project.
      // This is the source of truth - no hardcoded list needed.
      // NOTE: We iterate ALL parent services regardless of use=true/false,
      // because the parent's main service loop generates hostname/url/path
      // for every service whether enabled or not. The hub template needs those
      // variables too (e.g. LA_biocache_backend_hostname even when use=false).
      for (final LAService parentService in parent!.services) {
        final String serviceKey = parentService.nameInt;
        // Check if hub uses this service
        final LAService? hubService = services.cast<LAService?>().firstWhere(
          (LAService? s) => s?.nameInt == serviceKey && (s?.use ?? false),
          orElse: () => null,
        );

        final bool hubUsesService = hubService != null;

        // A hub-capable service the hub RUNS is the hub's own front-end: its
        // address is the hub's, always. This used to be decided by comparing the
        // hub's iniPath with the descriptor's name, on the theory that an
        // untouched path meant "not customised" -- but a hub normally keeps the
        // portal's paths and changes the SUBDOMAIN, so records-hub.l-a.site was
        // overwritten with the portal's records.l-a.site and every hub answered
        // on the portal's own URLs. Services the hub does not run are still
        // inherited: that is what makes its pages link to the portal's.
        if (hubUsesService && LAServiceDesc.get(serviceKey).hubCapable) {
          continue;
        }

        final List<String> varTypes = <String>[
          'path',
          'url',
          'hostname',
          'uses_subdomain',
        ];

        for (final String varType in varTypes) {
          // Handle special case for species_lists -> lists
          String actualKey = serviceKey;
          if (serviceKey == 'species_lists') {
            actualKey = 'lists';
          }

          final String fullKey = 'LA_${actualKey}_$varType';

          // Only inherit if parent has this variable
          if (parentConf.containsKey(fullKey)) {
            conf[fullKey] = parentConf[fullKey];
          }
        }

        // Also inherit the LA_use_<service> flag
        // Apply same name transformations as in the main service loop (lines 1728-1738)
        String actualKey = serviceKey;
        if (serviceKey == 'cas') {
          actualKey = 'CAS';
        }
        if (serviceKey == 'biocache_backend') {
          actualKey = 'biocache_store';
        }
        if (serviceKey == 'ala_bie') {
          actualKey = 'species';
        }
        // species_lists remains species_lists for LA_use_species_lists
        final String useKey = 'LA_use_$actualKey';
        // ...except for the four services a hub can run itself. There, "not in
        // use" is the hub's own statement -- a records-only hub says exactly
        // that by not using ala_bie and regions -- so taking the portal's flag
        // would render every hub with the portal's full set of front-ends, and
        // a hub that reuses the portal's branding would build one of its own.
        // Their ADDRESSES are still inherited above, which is what makes the
        // hub's pages link to the portal's species and regions.
        if (parentConf.containsKey(useKey) &&
            !LAServiceDesc.get(serviceKey).hubCapable) {
          conf[useKey] = parentConf[useKey];
        }
      }

      // Docker facts are portal-scoped: a hub owns no cluster, it runs inside the
      // portal's stack. The generator needs them to decide, in the hub inventory,
      // between host paths and container paths and to emit the hub's own aliases.
      for (final String key in const <String>[
        'LA_use_docker_compose',
        'LA_use_docker_swarm',
        'LA_docker_compose_hostname',
        'LA_docker_swarm_hostname',
        'LA_nginx_docker_internal_aliases_by_host',
        'LA_docker_extra_hosts_by_host',
        'LA_docker_stage_by_host',
        'LA_localhost_mode',
      ]) {
        if (parentConf.containsKey(key)) {
          conf[key] = parentConf[key];
        }
      }
    }

    return conf;
  }

  List<String> dockerServers() {
    final List<String> dList = <String>{
      ...getServiceDeploysForSomeService(dockerSwarm)
          .map(
            (LAServiceDeploy sd) => servers
                .firstWhereOrNull((LAServer s) => s.id == sd.serverId)
                ?.name,
          )
          .nonNulls,
      ...getServiceDeploysForSomeService(dockerCompose)
          .map(
            (LAServiceDeploy sd) => servers
                .firstWhereOrNull((LAServer s) => s.id == sd.serverId)
                ?.name,
          )
          .nonNulls,
    }.toList();
    dList.sort();
    return dList;
  }

  List<String> getServerServices({required String serverId}) {
    return serverServices[serverId] ?? <String>[];
  }

  List<String> getClusterServices({required String clusterId}) {
    return clusterServices[clusterId] ?? <String>[];
  }

  List<LAService> getServerServicesFull({
    required String id,
    required DeploymentType type,
  }) {
    final List<String> listS = type == DeploymentType.vm
        ? getServerServices(serverId: id)
        : getClusterServices(clusterId: id);
    return services.where((LAService s) => listS.contains(s.nameInt)).toList();
  }

  Map<String, List<LAService>> getServerServicesAssignable(
    DeploymentType type,
  ) {
    final List<String> canBeRedeployed = getServicesAssigned()
        .where(
          (String s) =>
              LAServiceDesc.get(s).allowMultipleDeploys &&
              LAServiceDesc.get(s).parentService == null,
        )
        .toList();
    final List<String> notAssigned = servicesNotAssigned();
    final List<LAService> eligible = services
        .where(
          (LAService s) =>
              (canBeRedeployed.contains(s.nameInt) ||
                  notAssigned.contains(s.nameInt)) &&
              (type == DeploymentType.vm ||
                  ((type == DeploymentType.dockerSwarm ||
                          type == DeploymentType.dockerCompose) &&
                      LAServiceDesc.listDockerCapableS.contains(s.nameInt))),
        )
        .toList();
    final Map<String, List<LAService>> results = <String, List<LAService>>{};
    if (type == DeploymentType.vm) {
      for (final LAServer server in servers) {
        final List<String> currentServerServicesIds = getServerServicesFull(
          id: server.id,
          type: type,
        ).map((LAService service) => service.id).toList();
        results[server.id] = eligible
            .where((LAService sv) => !currentServerServicesIds.contains(sv.id))
            .toList();
      }
    } else {
      // Borrowed clusters included: a hub assigns onto the portal's.
      for (final LACluster cluster in placement.clusters) {
        final List<String> currentClusterServicesIds = getServerServicesFull(
          id: cluster.id,
          type: type,
        ).map((LAService service) => service.id).toList();
        results[cluster.id] = eligible
            .where((LAService sv) => !currentClusterServicesIds.contains(sv.id))
            .toList();
      }
    }

    return results;
  }

  Map<String, List<String>> getServerServicesForTest() {
    return serverServices;
  }

  String suggestDirName() {
    return StringUtils.suggestDirName(shortName: shortName, id: id);
  }

  List<ProdServiceDesc> get prodServices {
    final List<ProdServiceDesc> allServices = <ProdServiceDesc>[];
    final Map<String, LAServiceDepsDesc> depsDesc = getDeps();
    getServicesNameListInUse().forEach((String nameInt) {
      final LAServiceDesc desc = LAServiceDesc.get(nameInt);
      final LAService service = getService(nameInt);
      String url = serviceFullUrl(desc, service);
      final String name = StringUtils.capitalize(desc.name);
      final String? help = nameInt == solr || nameInt == solrcloud
          ? 'Secure-your-LA-infrastructure#protect-you-solr-admin-interface'
          : nameInt == pipelines || nameInt == zookeeper
          ? 'Accessing-your-internal-web-interfaces'
          : null;
      final String tooltip = name != 'Index'
          ? serviceTooltip(name)
          : 'This is protected by default, see our wiki for more info';
      if (nameInt == solr) {
        url =
            "${StringUtils.removeLastSlash(url.replaceFirst("https", "http"))}:8983";
      }
      if (nameInt == cas) {
        url += 'cas';
      }
      final LAServiceDepsDesc? mainDeps = depsDesc[nameInt];
      List<BasicService>? deps;
      if (mainDeps != null) {
        deps = getDeps()[nameInt]!.serviceDepends;
      }
      final List<String> hostnames = getHostnames(nameInt);
      final List<LAServiceDeploy> sd = serviceDeploys
          .where((LAServiceDeploy sd) => sd.serviceId == service.id)
          .toList();
      final ServiceStatus st = sd.isNotEmpty
          ? sd[0].status
          : ServiceStatus.unknown;
      // if (nameInt != cas) {
      allServices.add(
        ProdServiceDesc(
          name: name,
          nameInt: nameInt,
          deps: deps,
          tooltip: tooltip,
          subtitle: hostnames.join(', '),
          serviceDeploys: sd,
          url: url,
          admin: desc.admin,
          alaAdmin: desc.alaAdmin,
          status: st,
          help: help,
          withoutUrl: desc.withoutUrl,
        ),
      );
    });
    return allServices;
  }

  String serviceFullUrl(LAServiceDesc desc, LAService service) {
    final String url = desc.isSubService
        ? getServiceE(desc.parentService!).fullUrl(useSSL, domain) +
              desc.path.replaceFirst(RegExp(r'^/'), '')
        : service.fullUrl(useSSL, domain);
    return url;
  }

  String serviceTooltip(String name) => 'Open the $name service';

  HostsServicesChecks _getHostServicesChecks(
    List<ProdServiceDesc> prodServices, [
    bool full = true,
  ]) {
    final HostsServicesChecks hostsChecks = HostsServicesChecks();
    final List<String> serversIds = serversWithServices()
        .map((LAServer s) => s.id)
        .toList();
    for (final ProdServiceDesc service in prodServices) {
      for (final LAServiceDeploy sd in service.serviceDeploys) {
        hostsChecks.setUrls(
          sd,
          service.urls,
          service.nameInt,
          serversIds,
          full,
        );
        try {
          final LAServer? server = placement.serverById(sd.serverId);
          if (server != null) {
            hostsChecks.add(
              sd,
              server,
              service.deps,
              service.nameInt,
              serversIds,
              full,
            );
          }
        } catch (e) {
          if (kDebugMode) {
            debugPrint('Error in _getHostServicesChecks: $e with SD: $sd');
          }
        }
      }
    }
    return hostsChecks;
  }

  Tuple2<List<ProdServiceDesc>, HostsServicesChecks> serverServicesToMonitor() {
    final List<ProdServiceDesc> services = prodServices;
    if (servicesToMonitor == null ||
        !const ListEquality<ProdServiceDesc>().equals(
          servicesToMonitor!.item1,
          prodServices,
        )) {
      final HostsServicesChecks checks = _getHostServicesChecks(
        services,
        false,
      );
      servicesToMonitor = Tuple2<List<ProdServiceDesc>, HostsServicesChecks>(
        services,
        checks,
      );
    }
    return servicesToMonitor!;
  }

  Map<String, LAServiceDepsDesc> getDeps() =>
      LAServiceDepsDesc.getDeps(alaInstallRelease);

  @override
  LAProject fromJson(Map<String, dynamic> json) => LAProject.fromJson(json);

  void updateService(LAService service) {
    final String serviceNameInt = service.nameInt;
    final int serviceInUse = getServicesNameListInUse().length;
    services = services
        .map((LAService s) => s.nameInt == serviceNameInt ? service : s)
        .toList();
    assert(serviceInUse == getServicesNameListInUse().length);
  }

  /// Directory names already in use by [projects] (and their hubs), used to
  /// keep a new project from landing on a configuration directory that another
  /// one already owns.
  static Set<String> dirNamesOf(List<LAProject> projects) {
    return projects
        .map((LAProject p) => p.dirName)
        .whereType<String>()
        .where((String d) => d.isNotEmpty)
        .toSet();
  }

  static List<LAProject> import({
    required String yoRcJson,
    Map<String, LAReleases>? laReleases,
  }) {
    final List<LAProject> list = <LAProject>[];
    final Map<String, dynamic> yoRc =
        ((json.decode(yoRcJson)
                    as Map<String, dynamic>)['generator-living-atlas']
                as Map<String, dynamic>)['promptValues']
            as Map<String, dynamic>;
    final LAProject p = LAProject.fromObject(yoRc, laReleases: laReleases);
    final List<LAProject> hubs = _importHubs(yoRc, p, laReleases);
    p.hubs = hubs;
    list.add(p);
    list.addAll(hubs);
    return list;
  }

  /// [load] reads [file]: the app passes Flutter's `rootBundle.loadString`
  /// (the templates ship as an asset), anything else a plain file read.
  static Future<List<LAProject>> importTemplates(
    String file, {
    required Future<String> Function(String path) load,
    Map<String, LAReleases>? laReleases,
  }) async {
    final List<LAProject> list = <LAProject>[];
    final String templatesS = await load(file);
    final List<dynamic> projectsJ = jsonDecode(templatesS) as List<dynamic>;

    for (final dynamic genJson in projectsJ) {
      final Map<String, dynamic> pJson =
          ((genJson as Map<String, dynamic>)['generator-living-atlas']
                  as Map<String, dynamic>)['promptValues']
              as Map<String, dynamic>;
      pJson['LA_id'] = null;
      final LAProject p = LAProject.fromObject(pJson, laReleases: laReleases);
      // The shipped sample shares its short name with any real portal called the
      // same ('LADemo' suggests 'lademo'), so taking the directory from the short
      // name lands it on top of that portal's configuration. The template already
      // carries a distinct LA_pkg_name: honour it here (templates only, a manual
      // yo-rc import keeps deriving it from the short name).
      final String? pkgName = pJson['LA_pkg_name'] as String?;
      if (pkgName != null &&
          LARegExp.ansibleDirnameRegexpPermissive.hasMatch(pkgName)) {
        p.dirName = pkgName;
      }
      final List<LAProject> hubs = _importHubs(pJson, p, laReleases);
      // Same reason as the portal above, and one more: a hub's dirName IS its
      // LA_pkg_name, which names its inventory directory inside the portal's
      // configuration, so two hubs of one portal must not derive the same
      // directory from their short names.
      final List<dynamic> hubsJson =
          (pJson['LA_hubs'] as List<dynamic>?) ?? <dynamic>[];
      for (int i = 0; i < hubs.length && i < hubsJson.length; i++) {
        final String? hubPkg =
            (hubsJson[i] as Map<String, dynamic>)['LA_pkg_name'] as String?;
        if (hubPkg != null &&
            LARegExp.ansibleDirnameRegexpPermissive.hasMatch(hubPkg)) {
          hubs[i].dirName = hubPkg;
        }
      }
      p.hubs = hubs;
      list.add(p);
      list.addAll(hubs);
    }
    return list;
  }

  static List<LAProject> _importHubs(
    Map<String, dynamic> pJson,
    LAProject parent, [
    Map<String, LAReleases>? laReleases,
  ]) {
    final List<LAProject> hubs = <LAProject>[];
    if (pJson['LA_hubs'] != null) {
      for (final dynamic hubJson in pJson['LA_hubs'] as List<dynamic>) {
        final LAProject hub = LAProject.fromObject(
          hubJson as Map<String, dynamic>,
          isHub: true,
          laReleases: laReleases,
        );
        hub.parent = parent;
        hub.adoptParentComposePlacement();
        hubs.add(hub);
      }
    }
    return hubs;
  }

  /// An imported hub names the machine each of its services runs on, and
  /// [fromObject] turns that into a server (and, on a compose host, a cluster)
  /// OWNED by the hub. When the machine is one of the portal's compose hosts
  /// the hub is really placed on the portal's cluster: reference it and drop
  /// the hub's own copy, which would otherwise be persisted as a second server
  /// row for the same machine. Machines the portal does not own stay the hub's.
  void adoptParentComposePlacement() {
    if (!isHub || parent == null) {
      return;
    }
    for (final LAServer own in List<LAServer>.from(servers)) {
      final LAServer? portalServer = parent!.servers.firstWhereOrNull(
        (LAServer s) => s.name == own.name,
      );
      if (portalServer == null) {
        continue;
      }
      final LACluster? portalCluster = parent!.clusters.firstWhereOrNull(
        (LACluster c) =>
            c.type == DeploymentType.dockerCompose &&
            c.serverId == portalServer.id,
      );
      if (portalCluster == null) {
        continue;
      }
      final Set<String> moved = <String>{};
      final Map<String, String> versions = <String, String>{};
      for (final LAServiceDeploy sd in serviceDeploys.where(
        (LAServiceDeploy sd) => sd.serverId == own.id,
      )) {
        versions.addAll(sd.softwareVersions);
      }
      moved.addAll(
        (serverServices[own.id] ?? <String>[]).where(
          (String n) =>
              n != dockerCompose && n != dockerSwarm && n != dockerCommon,
        ),
      );
      for (final LACluster c in clusters.where(
        (LACluster c) => c.serverId == own.id,
      )) {
        moved.addAll(clusterServices[c.id] ?? <String>[]);
        clusterServices.remove(c.id);
      }
      clusters.removeWhere((LACluster c) => c.serverId == own.id);
      serverServices.remove(own.id);
      serviceDeploys.removeWhere((LAServiceDeploy sd) => sd.serverId == own.id);
      servers.removeWhere((LAServer s) => s.id == own.id);
      if (moved.isNotEmpty) {
        assignByType(
          portalCluster.id,
          DeploymentType.dockerCompose,
          moved.toList(),
          versions,
        );
      }
    }
  }

  bool get inProduction => status == LAProjectStatus.inProduction;

  @override
  // ignore: avoid_equals_and_hash_code_on_mutable_classes
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is LAProject &&
          runtimeType == other.runtimeType &&
          id == other.id &&
          longName == other.longName &&
          shortName == other.shortName &&
          dirName == other.dirName &&
          domain == other.domain &&
          useSSL == other.useSSL &&
          const DeepCollectionEquality.unordered().equals(
            serverServices,
            other.serverServices,
          ) &&
          // Without these a change confined to a cluster assignment (a hub
          // placed on the portal's cluster) did not repaint the servers page.
          const DeepCollectionEquality.unordered().equals(
            clusterServices,
            other.clusterServices,
          ) &&
          const ListEquality<LACluster>().equals(clusters, other.clusters) &&
          additionalVariables == other.additionalVariables &&
          isCreated == other.isCreated &&
          isHub == other.isHub &&
          fstDeployed == other.fstDeployed &&
          advancedEdit == other.advancedEdit &&
          advancedTune == other.advancedTune &&
          status == other.status &&
          alaInstallRelease == other.alaInstallRelease &&
          generatorRelease == other.generatorRelease &&
          dockerComposeRelease == other.dockerComposeRelease &&
          mapBoundsFstPoint == other.mapBoundsFstPoint &&
          mapBoundsSndPoint == other.mapBoundsSndPoint &&
          lastCmdEntry == other.lastCmdEntry &&
          lastCmdDetails == other.lastCmdDetails &&
          parent == other.parent &&
          createdAt == other.createdAt &&
          const ListEquality<CmdHistoryEntry>().equals(
            cmdHistoryEntries,
            other.cmdHistoryEntries,
          ) &&
          const ListEquality<LAServer>().equals(servers, other.servers) &&
          const ListEquality<LAService>().equals(services, other.services) &&
          const ListEquality<LAVariable>().equals(variables, other.variables) &&
          const ListEquality<LAServiceDeploy>().equals(
            serviceDeploys,
            other.serviceDeploys,
          ) &&
          const ListEquality<LAProject>().equals(hubs, other.hubs) &&
          const DeepCollectionEquality.unordered().equals(
            checkResults,
            other.checkResults,
          ) &&
          const DeepCollectionEquality.unordered().equals(
            runningVersions,
            other.runningVersions,
          ) &&
          const DeepCollectionEquality.unordered().equals(
            selectedVersions,
            other.selectedVersions,
          ) &&
          mapZoom == other.mapZoom;

  @override
  // ignore: avoid_equals_and_hash_code_on_mutable_classes
  int get hashCode =>
      id.hashCode ^
      longName.hashCode ^
      shortName.hashCode ^
      dirName.hashCode ^
      domain.hashCode ^
      useSSL.hashCode ^
      const DeepCollectionEquality.unordered().hash(serverServices) ^
      isCreated.hashCode ^
      isHub.hashCode ^
      fstDeployed.hashCode ^
      advancedEdit.hashCode ^
      advancedTune.hashCode ^
      additionalVariables.hashCode ^
      status.hashCode ^
      alaInstallRelease.hashCode ^
      generatorRelease.hashCode ^
      dockerComposeRelease.hashCode ^
      mapBoundsFstPoint.hashCode ^
      mapBoundsSndPoint.hashCode ^
      lastCmdDetails.hashCode ^
      parent.hashCode ^
      const ListEquality<CmdHistoryEntry>().hash(cmdHistoryEntries) ^
      const ListEquality<LAServer>().hash(servers) ^
      const ListEquality<LAService>().hash(services) ^
      const ListEquality<LAVariable>().hash(variables) ^
      const ListEquality<LAServiceDeploy>().hash(serviceDeploys) ^
      const DeepCollectionEquality.unordered().hash(checkResults) ^
      const DeepCollectionEquality.unordered().hash(runningVersions) ^
      const DeepCollectionEquality.unordered().hash(selectedVersions) ^
      createdAt.hashCode ^
      mapZoom.hashCode;

  Map<String, String> getServiceDefaultVersions(
    LAService service, [
    Map<String, LAReleases>? laReleases,
  ]) {
    final Map<String, String> defVersions = <String, String>{};
    final String nameInt = service.nameInt;

    // Priority 1: Try to use the latest available version from backend
    if (laReleases != null && laReleases.containsKey(nameInt)) {
      final String? latestVersion = laReleases[nameInt]!.latest;
      if (latestVersion != null && latestVersion.isNotEmpty) {
        defVersions[nameInt] = latestVersion;
        return defVersions;
      }
    }

    // Priority 2 (last resort): Use hardcoded default versions if backend not available
    if (alaInstallRelease != null) {
      final String version = _setDefSwVersion(nameInt);
      // Keep the entry in the map even if empty, so dependency checks can find the service
      // Use empty string '' instead of 'custom' to avoid breaking other code
      defVersions[nameInt] = version; // Will be '' if no default version exists
    }

    return defVersions;
  }

  /// Get the user-selected version for a service, or the default version if none selected
  String? getSelectedOrDefaultVersion(
    String serviceName, [
    Map<String, LAReleases>? laReleases,
  ]) {
    if (selectedVersions.containsKey(serviceName)) {
      return selectedVersions[serviceName];
    }
    final LAService service = getService(serviceName);
    final Map<String, String> defaults = getServiceDefaultVersions(
      service,
      laReleases,
    );
    return defaults[serviceName];
  }

  String _setDefSwVersion(String nameInt) {
    final String? version =
        (alaInstallIsNotTagged(alaInstallRelease!)
                ? DefaultVersions.map.entries.first
                : DefaultVersions.map.entries.firstWhereOrNull(
                        (MapEntry<VersionConstraint, Map<String, String>> e) =>
                            e.key.allows(v(alaInstallRelease!)),
                      ) ??
                      DefaultVersions.map.entries.first)
            .value[nameInt];
    return version ?? '';
  }

  Map<String, dynamic> getServiceDetailsForVersionCheck() {
    final Map<String, dynamic> versions = <String, dynamic>{};
    for (final LAServiceDeploy sd in serviceDeploys) {
      final LAService? service = services.firstWhereOrNull(
        (LAService s) => s.id == sd.serviceId,
      );
      if (service == null) {
        continue;
      }
      final String serviceName = service.nameInt;
      final LAServiceDesc desc = LAServiceDesc.get(serviceName);
      if (!desc.withoutUrl) {
        versions[serviceName] = <String, String>{
          'server': sd.serviceId,
          'url': serviceName == cas
              ? '${serviceFullUrl(desc, service)}/cas/'
              : serviceFullUrl(desc, service),
        };
      }
    }
    return versions;
  }

  LAServer? getServerByName(String name) {
    return servers.firstWhereOrNull((LAServer s) => s.name == name);
  }

  LAServer? getServerById(String id) {
    return servers.firstWhereOrNull((LAServer s) => s.id == id);
  }

  bool get isPipelinesInUse => !isHub && getService(pipelines).use;

  bool get isPipelinesOnVM => serverServices.values.any(
    (List<String> services) => services.contains(pipelines),
  );

  bool get isPipelinesOnlyInClusters {
    if (!isPipelinesInUse) {
      return false;
    }
    return !isPipelinesOnVM;
  }

  // On docker-compose the pipelines orchestration is Airflow (not the Ansible
  // spark runner), so the pipelines runner UI doesn't apply.
  bool get isPipelinesInDocker =>
      isPipelinesInUse && isServiceInDockerCompose(pipelines);

  String get airflowUrl =>
      serviceFullUrl(LAServiceDesc.get(airflow), getService(airflow));

  bool get isGatusInUse => !isHub && getService(gatus).use;

  String get gatusUrl =>
      serviceFullUrl(LAServiceDesc.get(gatus), getService(gatus));

  // A data hub owns no infrastructure: it runs inside its parent's stack, so its
  // deployment mode is the parent's. Before this, every docker predicate answered
  // "false" for a hub, which is why hubs could only ever be deployed on VMs.
  bool get isDockerEnabled => isHub
      ? (parent?.isDockerEnabled ?? false)
      : (getService(dockerSwarm).use || getService(dockerCompose).use);

  // --- Infra-derived helpers (VM vs docker-compose) -------------------------
  // Docker infra "services" that don't count as real VM workloads.
  List<String> get _vmAssignedServices {
    final Set<String> assigned = <String>{};
    serverServices.forEach(
      (String id, List<String> names) => assigned.addAll(names),
    );
    assigned.removeWhere(
      (String n) => n == dockerCompose || n == dockerSwarm || n == dockerCommon,
    );
    return assigned.toList();
  }

  bool get hasVmServices => _vmAssignedServices.isNotEmpty;

  // Public view of the VM-assigned workload services (see _vmAssignedServices),
  // used by the deploy UI to preset a "VM only" selection.
  List<String> get vmAssignedServices => _vmAssignedServices;

  bool get hasDockerComposeServices =>
      placement.composeClusters.isNotEmpty &&
      getServicesAssigned(true).isNotEmpty;

  bool get isDockerComposeEnabled => isHub
      ? (parent?.isDockerComposeEnabled ?? false)
      : getService(dockerCompose).use;

  bool get isPureDockerCompose => hasDockerComposeServices && !hasVmServices;

  bool get isHybrid => hasDockerComposeServices && hasVmServices;

  bool isServiceOnVm(String name) =>
      getService(name).use &&
      serverServices.values.any((List<String> l) => l.contains(name));

  bool get hasBrandingOnVm =>
      getService(branding).use && isServiceOnVm(branding);

  // Services assigned to docker-compose clusters (workloads only).
  List<String> get dockerComposeAssignedServices {
    final Set<String> assigned = <String>{};
    for (final LACluster cluster in placement.composeClusters) {
      assigned.addAll(clusterServices[cluster.id] ?? <String>[]);
    }
    return assigned.toList();
  }

  // VM services that live on the same physical server as a docker-compose
  // cluster. la-docker-compose derives its enabled services from the inventory
  // groups of the compose host physical server, so these must always be passed
  // in skip_services or they would be (wrongly) started in docker too.
  List<String> get vmServicesOnComposeHosts {
    final Set<String> result = <String>{};
    for (final LACluster cluster in clusters.where(
      (LACluster c) => c.type == DeploymentType.dockerCompose,
    )) {
      final List<String> onHost =
          serverServices[cluster.serverId] ?? <String>[];
      result.addAll(
        onHost.where(
          (String n) =>
              n != dockerCompose && n != dockerSwarm && n != dockerCommon,
        ),
      );
    }
    return result.toList();
  }

  // skip_services matches individual service keys, so skipping a parent (e.g.
  // cas) must also skip its sub-services (userdetails, apikey, ...).
  static Set<String> _expandWithSubServices(Iterable<String> names) {
    final Set<String> expanded = <String>{...names};
    for (final String name in names) {
      expanded.addAll(
        LAServiceDesc.list(false)
            .where((LAServiceDesc desc) => desc.parentService?.toS() == name)
            .map((LAServiceDesc desc) => desc.nameInt),
      );
    }
    return expanded;
  }

  // Hybrid portals are deployed as two separate, self-contained runs (the user
  // picks one at launch), because the ala-install `ansiblew` and the
  // la-docker-compose leg don't mix in a single wrapper invocation:
  //   - VM leg:     old-style ala-install, positional services, no --ladocker.
  //   - Docker leg: la-docker-compose (--ladocker), compose is `all` by default.

  /// VM leg of a hybrid deploy: the ala-install run for the VM-assigned
  /// services (positional args, no `--ladocker`). Never emits `all`/docker
  /// services so ala-install never looks for the missing docker-compose.yml.
  DeployCmd buildVmLegDeployCmd(DeployCmd userCmd) {
    final List<String> vmSelectable = LAService.removeServicesDeployedTogether(
      _vmAssignedServices,
    );
    final List<String> selection = userCmd.deployServices;
    final List<String> vmSelected =
        (selection.isEmpty || selection.contains('all'))
        ? vmSelectable
        : selection.where(vmSelectable.contains).toList();
    return userCmd.copyWith(dockerCompose: false, deployServices: vmSelected);
  }

  /// Docker leg of a hybrid deploy: the la-docker-compose run. Compose is `all`
  /// (site.yml covers every docker service); granularity is the skip-list. VM
  /// services co-located on the compose host are always skipped so
  /// la-docker-compose doesn't start them, plus the user's manual skips.
  DeployCmd buildDockerLegDeployCmd(DeployCmd userCmd) {
    final Set<String> skips = <String>{
      ...userCmd.skipServices,
      ...vmServicesOnComposeHosts,
    };
    return userCmd.copyWith(
      dockerCompose: true,
      deployServices: <String>['all'],
      skipServices: _expandWithSubServices(skips).toList()..sort(),
    );
  }

  // Services that send email (via postfix on localhost). Confirmed against the
  // LA KB (Postfix-configuration): CAS, alerts, biocache-service, DOI, collectory.
  static final List<String> mailServices = <String>[
    cas,
    alerts,
    biocacheService,
    doi,
    collectory,
  ];

  bool get hasMailServicesOnVm => mailServices.any(isServiceOnVm);

  LAServer? getPipelinesMaster() {
    if (isPipelinesInUse && getVariableOrNull('pipelines_master') != null) {
      // && getServiceDeploysForSomeService(pipelines).length > 0) {
      if (getVariableOrNull('pipelines_master')!.value is String?) {
        final String? masterName =
            getVariableOrNull('pipelines_master')!.value as String?;
        if (masterName != null) {
          masterPipelinesServer = getServerByName(masterName);
          return masterPipelinesServer;
        }
      }
    }
    return null;
  }

  List<String> getIncompatibilities() {
    final List<String> allIncompatibilities = <String>[];
    for (final List<String> serverServices in serverServices.values) {
      if (serverServices.isNotEmpty) {
        final Set<String> incompatible = <String>{};
        for (final String first in serverServices) {
          for (final String second in serverServices) {
            // debugPrint("$first compatible with $second");
            if (first != second &&
                !LAServiceDesc.get(first).isCompatibleWith(
                  alaInstallRelease,
                  LAServiceDesc.get(second),
                )) {
              incompatible.addAll(<String>{first, second});
            }
          }
        }
        if (incompatible.isNotEmpty) {
          allIncompatibilities.add(
            incompatible.length == 2
                ? "Services ${incompatible.join(' and ')} can't be installed together"
                : "Services ${incompatible.join(', ')} can't be installed together",
          );
        }
      }
    }
    return allIncompatibilities;
  }

  /// One warning per server, not one per service.
  ///
  /// Assigning services to a docker-compose host directly is the mistake a new
  /// user makes by default, because nothing on the screen explains that the
  /// cluster is a separate target. Emitting a line per service turned that into a
  /// screenful of identical alerts with no hint of what to do about it.
  List<String> getDockerComposeVMWarnings() {
    final List<String> warnings = <String>[];
    serverServices.forEach((String serverId, List<String> services) {
      if (services.contains(dockerCompose)) {
        final LAServer? server = getServerById(serverId);
        if (server != null) {
          final List<String> misplaced = services
              .where(
                (String serviceName) =>
                    serviceName != dockerSwarm &&
                    serviceName != dockerCompose &&
                    serviceName != dockerCommon,
              )
              .map((String serviceName) => LAServiceDesc.get(serviceName).name)
              .toList();
          if (misplaced.isNotEmpty) {
            warnings.add(
              '${server.name} is a Docker Compose host, so its services belong to its Docker Compose cluster and not to the VM itself. '
              'Move ${misplaced.join(', ')} to the cluster, or use a different VM for them.',
            );
          }
        }
      }
    });
    return warnings;
  }

  bool get showSoftwareVersions => !isHub;

  bool get showToolkitDeps => !isHub;

  void _addDockerClusterIfNotExists({
    String? serverId,
    DeploymentType type = DeploymentType.dockerSwarm,
  }) {
    if (kDebugMode) {
      debugPrint(
        '🔧 _addDockerClusterIfNotExists called: serverId=$serverId, type=$type',
      );
    }

    // Defensive check: cannot create cluster without serverId
    if (serverId == null) {
      if (kDebugMode) {
        debugPrint('  ⚠ Cannot create cluster: serverId is null');
      }
      return;
    }

    if (type == DeploymentType.dockerSwarm) {
      if (!clusters.any(
        (LACluster c) =>
            c.serverId == serverId && c.type == DeploymentType.dockerSwarm,
      )) {
        final LAServer? server = getServerById(serverId);
        if (kDebugMode) {
          debugPrint(
            '  ✓ Creating Docker Swarm cluster for server: ${server?.name ?? serverId}',
          );
        }
        final LACluster newCluster = LACluster(
          id: ObjectId().toString(),
          projectId: id,
          serverId: serverId,
          name: 'Docker Swarm on ${server?.name ?? serverId}',
          // ignore: avoid_redundant_argument_values
          type: DeploymentType.dockerSwarm,
        );
        clusters.add(newCluster);
        // Initialize clusterServices entry to maintain consistency
        if (!clusterServices.containsKey(newCluster.id)) {
          clusterServices[newCluster.id] = <String>[];
        }
      } else {
        if (kDebugMode) {
          debugPrint('  ⚠ Docker Swarm cluster already exists for this server');
        }
      }
    } else if (type == DeploymentType.dockerCompose) {
      if (!clusters.any(
        (LACluster c) =>
            c.serverId == serverId && c.type == DeploymentType.dockerCompose,
      )) {
        final LAServer? server = getServerById(serverId);
        if (kDebugMode) {
          debugPrint(
            '  ✓ Creating Docker Compose cluster for server: ${server?.name ?? serverId} (serverId: $serverId)',
          );
        }
        final LACluster newCluster = LACluster(
          id: ObjectId().toString(),
          projectId: id,
          serverId: serverId,
          name: 'Docker Compose on ${server?.name ?? serverId}',
          type: DeploymentType.dockerCompose,
        );
        clusters.add(newCluster);
        // Initialize clusterServices entry to maintain consistency
        if (!clusterServices.containsKey(newCluster.id)) {
          clusterServices[newCluster.id] = <String>[];
        }
        if (kDebugMode) {
          debugPrint(
            '  ✓ Created cluster: id=${newCluster.id}, serverId=${newCluster.serverId}',
          );
        }
      } else {
        if (kDebugMode) {
          debugPrint(
            '  ⚠ Docker Compose cluster already exists for this server',
          );
        }
      }
    }
  }
}
