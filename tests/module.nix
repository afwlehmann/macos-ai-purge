# Evaluation-time tests for the module. Fails evaluation (and therefore
# `nix flake check`) with the list of failing tests.
{
  lib,
  pkgs,
  home-manager,
  module,
}:
let
  catalog = import ../modules/catalog.nix;
  helpers = import ../modules/lib.nix { inherit lib; };
  profilePath = "Library/Application Support/macos-ai-purge/macos-ai-purge.mobileconfig";

  # Evaluate the module (enabled by default) with extra modules.
  evalWith =
    extraModules:
    home-manager.lib.homeManagerConfiguration {
      inherit pkgs;
      modules = [
        module
        {
          home = {
            username = "test";
            homeDirectory = "/Users/test";
            stateVersion = "26.05";
          };
          programs.macosAiPurge.enable = lib.mkDefault true;
        }
      ]
      ++ extraModules;
    };
  eval = settings: evalWith [ { programs.macosAiPurge = settings; } ];
  activationOf = hm: hm.config.home.activation.macosAiPurge.data;
  cfgOf = settings: (eval settings).config.programs.macosAiPurge;
  defaultsOf = settings: (eval settings).config.targets.darwin.defaults;
  profileOf = settings: (eval settings).config.home.file.${profilePath}.source.text;
  hasKey = key: text: lib.hasInfix "<key>${key}</key>" text;
  rejected =
    settings:
    let
      result = builtins.tryEval (
        builtins.deepSeq (cfgOf settings) (eval settings).activationPackage.drvPath
      );
    in
    !result.success;

  allTrue = lib.genAttrs (lib.attrNames catalog.privacy) (_: true);
  recommendedOff = [
    "analytics"
    "personalized-ads"
    "siri-data-sharing"
    "search-data-sharing"
    "spotlight-web-results"
    "lookup-suggestions"
    "network-ds-store-files"
  ];
  withOff = names: allTrue // lib.genAttrs names (_: false);

  # RemoveMacAI v1.6.0 data that the catalog mirrors.
  upstreamFeatures = [
    "chatgpt"
    "genmoji"
    "image-playground"
    "inline-predictions"
    "mail"
    "messages-summaries"
    "notes-summaries"
    "notification-summaries"
    "photos-clean-up"
    "safari-summaries"
    "siri"
    "spatial-photos"
    "writing-tools"
    "xcode-completion"
  ];
  upstreamModelSets = {
    foundation = "com.apple.MobileAsset.UAF.FM.GenerativeModels";
    visual = "com.apple.MobileAsset.UAF.FM.Visual";
    spatial = "com.apple.MobileAsset.UAF.Photos.SpatialPhotosRelive";
    cleanup = "com.apple.MobileAsset.UAF.Photos.MagicCleanup";
    code = "com.apple.MobileAsset.UAF.FM.CodeLM";
  };
  upstreamPrivacyModes = {
    analytics = "recommended";
    personalized-ads = "recommended";
    siri-data-sharing = "recommended";
    search-data-sharing = "recommended";
    spotlight-web-results = "recommended";
    lookup-suggestions = "recommended";
    safari-suggestions = "privacy";
    game-center = "privacy";
    network-ds-store-files = "recommended";
    icloud-default-save = null;
  };
  upstreamMdmOnlyKeys = [
    "allowedExternalIntelligenceWorkspaceIDs"
    "allowRosettaUsageAwareness"
    "allowSafariHistoryClearing"
    "allowSafariPrivateBrowsing"
    "forceBypassScreenCaptureAlert"
  ];

  # Values of `key` in the plist text under the given tag, e.g. "string".
  valuesOf =
    tag: key: text:
    map (part: builtins.head (builtins.match "[[:space:]]*<${tag}>([^<]*)</${tag}>.*" part)) (
      lib.tail (lib.splitString "<key>${key}</key>" text)
    );
  valueOf =
    tag: key: text:
    let
      values = valuesOf tag key text;
    in
    if values == [ ] then null else builtins.head values;
  hasPair =
    tag: key: value: text:
    valuesOf tag key text == [ value ];

  # Model download block.
  blockUrl = "https://updates.cdn-apple.com/macos-ai-purge-blocked/";
  overrideKey = set: "DownloadServerBaseURLOverride-${catalog.modelSets.${set}}";
  # Block URL forced per model set, null when the set is not blocked.
  blockUrls =
    settings:
    lib.mapAttrs (s: _: valueOf "string" (overrideKey s) (profileOf settings)) catalog.modelSets;
  allBlocked = lib.genAttrs (lib.attrNames catalog.modelSets) (_: blockUrl);
  allFeaturesOn = {
    aiFeatures = lib.genAttrs upstreamFeatures (_: true);
  };
  uuids = valuesOf "string" "PayloadUUID" (profileOf { });
  markerHash = valueOf "string" "profileHash";

  failures = lib.runTests {
    testModeAppleEqualsNull = {
      expr = (cfgOf { mode = "apple"; }).privacySettings;
      expected = (cfgOf { mode = null; }).privacySettings;
    };
    testModeAppleKeepsAppleDefaults = {
      expr = (cfgOf { mode = "apple"; }).privacySettings;
      expected = allTrue;
    };
    testModeRecommendedIsDefault = {
      expr = (cfgOf { }).privacySettings;
      expected = withOff recommendedOff;
    };
    testModePrivacyAddsSafariAndGameCenter = {
      expr = (cfgOf { mode = "privacy"; }).privacySettings;
      expected = withOff (
        recommendedOff
        ++ [
          "safari-suggestions"
          "game-center"
        ]
      );
    };
    testExplicitSettingOverridesMode = {
      expr =
        (cfgOf {
          mode = "privacy";
          privacySettings.game-center = true;
        }).privacySettings.game-center;
      expected = true;
    };

    testAiFeaturesOffByDefault = {
      expr = hasKey "allowWritingTools" (profileOf { });
      expected = true;
    };
    testEnabledAiFeatureNotRestricted = {
      expr = hasKey "allowWritingTools" (profileOf {
        aiFeatures.writing-tools = true;
      });
      expected = false;
    };
    testEnabledAiFeatureKeepsItsModels = {
      expr =
        hasKey "DownloadServerBaseURLOverride-com.apple.MobileAsset.UAF.FM.GenerativeModels"
          (profileOf {
            aiFeatures.writing-tools = true;
          });
      expected = false;
    };
    testModelsBlockedByDefault = {
      expr = map (s: hasKey "DownloadServerBaseURLOverride-${s}" (profileOf { })) (
        lib.attrValues catalog.modelSets
      );
      expected = map (_: true) (lib.attrValues catalog.modelSets);
    };
    testModelBlockingPerSet = {
      expr =
        hasKey "DownloadServerBaseURLOverride-com.apple.MobileAsset.UAF.Photos.SpatialPhotosRelive"
          (profileOf {
            blockModelDownloads.spatial = false;
          });
      expected = false;
    };
    testNoMdmOnlyKeysInProfile = {
      expr = lib.filter (
        k:
        hasKey k (profileOf {
          mode = "privacy";
        })
      ) catalog.mdmOnlyKeys;
      expected = [ ];
    };
    testLockedPrivacyItemGoesIntoProfile = {
      expr = hasKey "allowDiagnosticSubmission" (profileOf { });
      expected = true;
    };
    testLockedPrivacyItemOmittedWhenEnabled = {
      expr = hasKey "allowDiagnosticSubmission" (profileOf {
        mode = "apple";
      });
      expected = false;
    };

    testUserDefaultWrittenWhenOff = {
      expr = (defaultsOf { })."com.apple.desktopservices".DSDontWriteNetworkStores;
      expected = true;
    };
    # Home Manager declares this key itself (default null = not written).
    testUserDefaultOmittedWhenOn = {
      expr = (defaultsOf { mode = "apple"; })."com.apple.desktopservices".DSDontWriteNetworkStores;
      expected = null;
    };
    testIcloudDefaultSaveOff = {
      expr =
        (defaultsOf { privacySettings.icloud-default-save = false; })
        .NSGlobalDomain.NSDocumentSaveNewDocumentsToCloud;
      expected = false;
    };

    testUnknownPrivacySettingRejected = {
      expr = rejected { privacySettings.bogus = false; };
      expected = true;
    };
    testUnknownAiFeatureRejected = {
      expr = rejected { aiFeatures.bogus = true; };
      expected = true;
    };
    testUnknownModelSetRejected = {
      expr = rejected { blockModelDownloads.spacial = false; };
      expected = true;
    };
    testUnsupportedMacosVersionRejected = {
      expr = rejected { macosVersion = 25; };
      expected = true;
    };
    testUnknownModeRejected = {
      expr = rejected { mode = "strict"; };
      expected = true;
    };

    # auto_opt_in is only written when some AI feature is off.
    testOptOutWrittenByDefault = {
      expr = (defaultsOf { })."com.apple.CloudSubscriptionFeatures.optIn".auto_opt_in or null;
      expected = false;
    };
    testOptOutOmittedWhenAllFeaturesEnabled = {
      expr =
        (defaultsOf {
          aiFeatures = lib.genAttrs (lib.attrNames catalog.features) (_: true);
        })
          ? "com.apple.CloudSubscriptionFeatures.optIn";
      expected = false;
    };

    # A bool from one module and a per-set value from another merge.
    testBlockModelDownloadsMergesAcrossModules = {
      expr =
        (evalWith [
          { programs.macosAiPurge.blockModelDownloads = true; }
          { programs.macosAiPurge.blockModelDownloads.spatial = false; }
        ]).config.programs.macosAiPurge.blockModelDownloads;
      expected = lib.genAttrs (lib.attrNames catalog.modelSets) (s: s != "spatial");
    };
    testBlockModelDownloadsFalseDisablesAll = {
      expr = (cfgOf { blockModelDownloads = false; }).blockModelDownloads;
      expected = lib.genAttrs (lib.attrNames catalog.modelSets) (_: false);
    };

    # Model download block: a missing folder on Apple's download server.
    testBlockUrlIsForcedInMobileAssetDomain = {
      expr = {
        domain = hasKey "com.apple.MobileAsset" (profileOf { });
        urls = blockUrls { };
      };
      expected = {
        domain = true;
        urls = allBlocked;
      };
    };
    testBlockUrlIsOnApplesServerWithTrailingSlash = {
      expr = lib.all (u: builtins.match "https://updates\\.cdn-apple\\.com/.+/" u != null) (
        lib.attrValues (blockUrls { })
      );
      expected = true;
    };
    testProfileHasNoLoopbackHost = {
      expr = map (host: lib.hasInfix host (profileOf { })) [
        "127.0.0.1"
        "localhost"
      ];
      expected = [
        false
        false
      ];
    };
    testEnabledFeatureUnblocksOnlyItsSets = {
      expr = blockUrls { aiFeatures.writing-tools = true; };
      expected = allBlocked // {
        foundation = null;
      };
    };
    testFeatureWithoutModelSetKeepsAllSetsBlocked = {
      expr = blockUrls { aiFeatures.chatgpt = true; };
      expected = allBlocked;
    };
    testSingleUserSetFreedByItsFeature = {
      expr = blockUrls { aiFeatures.xcode-completion = true; };
      expected = allBlocked // {
        code = null;
      };
    };
    testNoModelBlockWhenBlockingIsDisabled = {
      expr =
        map
          (
            infix:
            lib.hasInfix infix (profileOf {
              blockModelDownloads = false;
            })
          )
          [
            "DownloadServerBaseURLOverride-"
            "com.apple.MobileAsset"
          ];
      expected = [
        false
        false
      ];
    };
    testNoModelBlockWithEveryFeatureEnabled = {
      expr = map (infix: lib.hasInfix infix (profileOf allFeaturesOn)) [
        "DownloadServerBaseURLOverride-"
        "com.apple.MobileAsset"
      ];
      expected = [
        false
        false
      ];
    };
    testModelBlockStaysOutOfUserDefaults = {
      expr = defaultsOf { } ? "com.apple.MobileAsset";
      expected = false;
    };

    # Version gating (helper used by the module), with a dummy 27-only entry.
    testVersionGateHidesNewerEntries = {
      expr = lib.attrNames (
        helpers.available 26 {
          old = { };
          new.since = 27;
        }
      );
      expected = [ "old" ];
    };
    testVersionGateShowsEntriesOnTheirVersion = {
      expr = lib.attrNames (
        helpers.available 27 {
          old = { };
          new.since = 27;
        }
      );
      expected = [
        "new"
        "old"
      ];
    };

    # Catalog parity with RemoveMacAI v1.6.0.
    testModelSetsMatchUpstream = {
      expr = catalog.modelSets;
      expected = upstreamModelSets;
    };
    testFeaturesMatchUpstream = {
      expr = lib.attrNames catalog.features;
      expected = upstreamFeatures;
    };
    testFeatureVersionGatesMatchUpstream = {
      expr = {
        gated = lib.attrNames (lib.filterAttrs (_: f: (f.since or 15) != 15) catalog.features);
        on26 = lib.attrNames (helpers.available 26 catalog.features);
      };
      expected = {
        gated = [ "spatial-photos" ];
        on26 = upstreamFeatures;
      };
    };
    testPrivacyModesMatchUpstream = {
      expr = lib.mapAttrs (_: p: p.mode or null) catalog.privacy;
      expected = upstreamPrivacyModes;
    };
    testPrivacyPresetsMatchUpstream = {
      expr =
        map
          (
            m:
            lib.sort builtins.lessThan (
              lib.attrNames (lib.filterAttrs (_: on: !on) (cfgOf { mode = m; }).privacySettings)
            )
          )
          [
            "recommended"
            "privacy"
          ];
      expected = [
        (lib.sort builtins.lessThan recommendedOff)
        (lib.sort builtins.lessThan (
          recommendedOff
          ++ [
            "safari-suggestions"
            "game-center"
          ]
        ))
      ];
    };
    testMdmOnlyKeysMatchUpstream = {
      expr = catalog.mdmOnlyKeys;
      expected = upstreamMdmOnlyKeys;
    };
    testKnowledgeGraphNotPorted = {
      expr = {
        rejected = rejected { privacySettings.knowledge-graph = false; };
        inCatalog = lib.elem "knowledge-graph" (lib.attrNames catalog.privacy);
      };
      expected = {
        rejected = true;
        inCatalog = false;
      };
    };
    testFeatureAndPrivacyIdsAreDisjoint = {
      expr = lib.intersectLists (lib.attrNames catalog.features) (lib.attrNames catalog.privacy);
      expected = [ ];
    };
    testNoCatalogRestrictionKeyIsMdmOnly = {
      expr = lib.intersectLists catalog.mdmOnlyKeys (
        lib.concatMap (e: e.restrictions or [ ]) (
          lib.attrValues catalog.features ++ lib.attrValues catalog.privacy
        )
      );
      expected = [ ];
    };
    testEveryModelSetIsUsedByAFeature = {
      expr = lib.filter (
        s: !lib.any (f: lib.elem s (f.modelSets or [ ])) (lib.attrValues catalog.features)
      ) (lib.attrNames catalog.modelSets);
      expected = [ ];
    };
    testFeatureModelSetsExist = {
      expr = lib.filter (s: !catalog.modelSets ? ${s}) (
        lib.concatMap (f: f.modelSets or [ ]) (lib.attrValues catalog.features)
      );
      expected = [ ];
    };

    # Leftover profiles are reported, also when the module is disabled.
    testMarkerCarriesIdentifier = {
      expr =
        builtins.match
          ".*<key>macosAiPurgeIdentifier</key>[[:space:]]*<string>com.afwlehmann.macos-ai-purge</string>.*"
          (profileOf { }) != null;
      expected = true;
    };
    testActivationWarnsAboutOtherProfiles = {
      expr = lib.hasInfix "old identifier" (activationOf (eval { }));
      expected = true;
    };
    testDisabledModuleWarnsAboutInstalledProfile = {
      expr = lib.hasInfix "the module is disabled" (
        activationOf (evalWith [ { programs.macosAiPurge.enable = false; } ])
      );
      expected = true;
    };
    testDisabledModuleWritesNothing = {
      expr =
        let
          hm = evalWith [ { programs.macosAiPurge.enable = false; } ];
        in
        hm.config.home.file ? ${profilePath};
      expected = false;
    };

    # Profile structure (upstream SelfTest.swift).
    testPayloadUuidsAreUnique = {
      expr = {
        unique = lib.unique uuids == uuids;
        enough = builtins.length uuids >= 3;
      };
      expected = {
        unique = true;
        enough = true;
      };
    };
    testPayloadUuidsAreV5Style = {
      expr = lib.all (
        u: builtins.match "[0-9A-F]{8}-[0-9A-F]{4}-5[0-9A-F]{3}-8[0-9A-F]{3}-[0-9A-F]{12}" u != null
      ) uuids;
      expected = true;
    };
    testProfileIsAConfigurationProfile = {
      expr = lib.last (valuesOf "string" "PayloadType" (profileOf { }));
      expected = "Configuration";
    };
    testProfileHasSystemScope = {
      expr = hasPair "string" "PayloadScope" "System" (profileOf { });
      expected = true;
    };
    testProfileIsRemovable = {
      expr =
        builtins.match ".*<key>PayloadRemovalDisallowed</key>[[:space:]]*<false/>.*" (profileOf { })
        != null;
      expected = true;
    };
    testMarkerCarriesProfileHash = {
      expr = builtins.match "[0-9a-f]{64}" (markerHash (profileOf { })) != null;
      expected = true;
    };
    testMarkerCarriesMacosVersion = {
      expr = hasPair "integer" "macosVersion" "26" (profileOf { });
      expected = true;
    };
    testMarkerFollowsMacosVersion = {
      expr = valuesOf "integer" "macosVersion" (profileOf {
        macosVersion = 27;
      });
      expected = [ "27" ];
    };
    testDescriptionNamesMacosVersion = {
      expr =
        map
          (
            v:
            lib.hasInfix "macOS ${v}" (profileOf {
              macosVersion = lib.toInt v;
            })
          )
          [
            "26"
            "27"
          ];
      expected = [
        true
        true
      ];
    };

    # Activation compares the marker hash; a changed hash asks for re-approval.
    testActivationCarriesProfileHash = {
      expr = lib.hasInfix (markerHash (profileOf { })) (activationOf (eval { }));
      expected = true;
    };
    testActivationHasNoBlockUrl = {
      expr = lib.hasInfix blockUrl (activationOf (eval { }));
      expected = false;
    };
    testProfileHashCoversSettingsAndMacosVersion = {
      expr = map (s: markerHash (profileOf s) != markerHash (profileOf { })) [
        { aiFeatures.writing-tools = true; }
        { macosVersion = 27; }
      ];
      expected = [
        true
        true
      ];
    };

    # Reverse-DNS identifiers only.
    testIdentifierTrailingDotRejected = {
      expr = rejected { profile.identifier = "com.example."; };
      expected = true;
    };
    testIdentifierDoubleDotRejected = {
      expr = rejected { profile.identifier = "com..example"; };
      expected = true;
    };
    testIdentifierWithDashAccepted = {
      expr = rejected { profile.identifier = "com.example.my-profile"; };
      expected = false;
    };
    testNoDoubleDotInPayloadIdentifiers = {
      expr = lib.hasInfix ".." (profileOf { });
      expected = false;
    };
  };
in
if failures == [ ] then
  pkgs.runCommand "macos-ai-purge-module-tests" { } "touch $out"
else
  throw "macos-ai-purge module tests failed:\n${lib.generators.toPretty { } failures}"
