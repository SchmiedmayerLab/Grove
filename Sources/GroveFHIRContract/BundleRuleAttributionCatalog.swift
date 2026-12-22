//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

/// Exact rule identities for the scoped graph checks. A different inventory requires a new reviewed mapping.
enum BundleRuleAttributionCatalog {
    struct Profile {
        let identity: [String]
        let effectiveRuleCount: Int
        let effectiveReferenceCount: Int
        let fingerprints: [Int: String]
        let referenceObligations: [BundleRuleEvidence.ReferenceObligation]
    }

    // These exact inventories have identical mapped rule and reference rows and profile rule counts.
    private static let inventories: [String: Set<String>] = [
        "9979c5e1d9f2a67a05c8dcc78cf33e133f89171e": ["2debef015f64c0f02797e9a957fd436bb1146a897f65809409aea41c9b5ebf2e"],
        "66a22f1f567b31d8dce43b14ddd4713c34cea135": [
            "4332229810baafeda3359aeb05653a21d6d9ce41d5b836321a18b1e4f655a05a",
            "9f316b01ef2f607aa245a5a6d76873fc30c63bd9003ab4e1a47bd4c028a91c57",
            "87a3b141db56109d7b09080881350ad4aac900be00cfe7cf736f4b009f8e28d5",
            "67bdca916b18137ecef79b6ddb65b8834f6cdb15656881f7ac72ab3d65323c5f",
            "3acb7b1368ab1bbcaeda7935aac884d32b7b07fa825eef9f027e05dc5778f399"
        ],
        "67cdc0bbd97b6881a185a9847279a149b3be6df8": [
            "abc3282750d790713f7e6c9b840608eabe3ed1ae9e2bdc65035a0d0bfc1c2c47",
            "d89a2ce8ee26b67cbe2a479d4c1cabc0282a39445b604a96eb670c1ab0523f8e",
            "a9f69dc2939aa27a359fc999b60cf4d5b829f5f560d2d1c84e2161cdc2f65a3b"
        ],
        "c8ef98700840a3895dd80f6d8b11a073e31199b7": ["72dcba40198e965b7bbce70e085462e9499da0a0a0e6ae062eaebe825afa3ea0"],
        "6563c4530463812b794baabfd0ff9a3e4737421c": ["2d5d5e2cf382ca5b1d22885b6906c2e15bb9b848abfea631ceb7e5f2bbd2c34b"],
        "3466af3753033fd6bad0a3c91534f45d23af7c83": ["1831999ce1263617d0374da74879161e65166330aa8069831fa25ff93b1a7915"],
        "f6dd37f9a191a2579798bbaff6404097947562d4": [
            "3e55f2fb62f265c0a70f7261a276737d9ed6181ac24562a2ddd82cffb2e759e8",
            "1f2d24826e78383d73e170c87bea82c613e8b6692942fc62394f4db2a02ff1b6",
            "a1821e877d692845e5a900f0eff32a5db649f5e14cba0d4b4428b24e291c6981",
            "7c86418ee0898357d3c00e9afa77887a2e5ed4e6997076c8918c438919d4a3d4",
            "ab572efa05748a9f5ed0ccb5489e48d6d33787b5059caf46f4dc0443b4043a0d"
        ]
    ]
    static var inventorySHA256: String? {
        let actual = GeneratedProfileValidation.coverageSHA256
        guard inventories[GeneratedProfileValidation.guideRevision]?.contains(actual) == true,
              GeneratedProvenanceValidation.guideRevision == GeneratedProfileValidation.guideRevision else {
            return nil
        }
        return actual
    }
    static let profiles = [exchangeBundle, healthConnect, healthKit, mobile, providers, sensorKit]

    static func profile(canonical: String) -> Profile? {
        guard inventorySHA256 != nil else {
            return nil
        }
        return profiles.first { $0.identity[1].utf8.elementsEqual(canonical.utf8) }
    }
}


extension BundleRuleAttributionCatalog {
    private static let exchangeBundle = Profile(
        identity: [
            "org.grovealliance.fhir.mobile#0.10.0",
            "https://grovealliance.org/fhir/mobile/StructureDefinition/grove-mobile-exchange-bundle",
            "0.10.0"
        ],
        effectiveRuleCount: 339,
        effectiveReferenceCount: 58,
        fingerprints: [
            16686: "bd5acf1d2379c7b9487cfb2c12bb0bbd7fdbc20b4c3ae6d8d60e55da75f56278",
            16687: "cbacb9f3373d67f6ad3edb8896d090a09c83da055b47ece899c62b622e0b26cf",
            16688: "82da96f66b2c4dd6a0dc13f3232155fb3b917cafc09d9ed10d7a9b9c68690e2f",
            16689: "9c589a448f828ee0c7f894c18ec37a2f96f93ae2313d83fc4f0e42b1e33bcd6d",
            16690: "95d354cfd42cb9f9fb32e80e7b4a10d471363894b89dda6edb0c73c474649303",
            16691: "1ce9b3321e2e04580e7f35568558ac8bff03862a17b14b4a993044286991df53",
            16692: "625017ff99f09a3666e000bfdd604cc1b7e5075d584304a665ee0315a87918b4",
            16693: "d729106f9f83d9af1f541bbe59b96a86068540997b7ff46cf6c06b6b82b345dd",
            16694: "6532af96bbfd515b1ebb33d920c718bd79005dae0b50bd3539c975650e55794f",
            16695: "9fe881cba51f393eed61a29f58a75c75d511d7ab068dd9e78399d254a9dd355d",
            16696: "37b49683a431a3a551ba5338c7353a4dca54ab6a2ec67db38e912f12ccca759e",
            16697: "14a0d2b4bce4ca3a642cda7d7deb532174315b9aef7453e374b79f7582af2f31",
            16698: "e090b21beba72d803f2f42ac29c4d8798f33fabda44a018822730fe43da5e9ec",
            16699: "594f3bdb192c0933c7738f5d6bc5e381029401b890dacd5ef42aa5dd0f323c77",
            16700: "c9ad170164c33a8e287f86e9c8e56bc6d3a1e3c598c9af2157fe615171b66a8a",
            16701: "e74360c3959902f8853c3ace6b55d2faa6d9799a7a04c8b5052e1b28f273c6ed",
            16702: "3eabcb2d19238d27128fe68bfb54958833fe313b6611fec348c62651f3e2dc0b",
            16703: "6da8214ee867af7d42048636fd46ba21785d34d854d5e055f584987e32feebb3",
            16704: "ba988a9b32cd08e96e627518a5f5a4a7f0fbf5620dd68b9e806ea48e372cbbe9",
            16705: "da860b68f0824ffe9868369c7b58e5f9fa8d2c04659374d51261cbded78f6e9b",
            16706: "9ccd7676e862c6985de15a7396f2414e3b8bdd5f8e2120f649c7e1fa5295aacb",
            16707: "cd5747b2b09c8ce6ed0ba8c34311a82015e72c4a14287b15d14f2eda1191b6f4",
            16708: "044ca2698d4253e4da6529a0d203cae7e9434159a455043da7f50ee5ed28282e",
            16709: "6a2bbeb2d16003842a579d13494add9ccaada0583be301d4f186208405eb4e26",
            16783: "637a8a93e1a12eb01caaaaf95acdf6221240b71226072e179197886a58a8f15a",
            16786: "3ce540d49b19222ccf90f3f3569be4e9fc5802ca942bdcaf278114dcf91238a2",
            16787: "68688e5502e784c113af4c8d1097b46d2c0775890cea3e3b24dbb38551010a6d",
            16788: "4141ceef6f6060376774b3001962359301bff1680887c05c8e7040d6cc2c7136",
            16789: "fbae6b5b1094a0751abfd2a749c1251e97612228da5c51f85952c8771288cc5d",
            16790: "d9b8e2ad18cd20774ed61ccce779b2900c5defca45c750fe107692644f36ce54",
            16792: "3f43ab124c95498080fc3165a122baa75f68abd5d85a50e19af512dcc1673076",
            16793: "40ac55c50f8e7dde20214777f457d9bac0a31d98700a438a62b515d8fb392f91",
            16795: "c0b5154dcafac6533fcf3b4d18b94cefdfe9820fea2c28dd7e88034fe9c408c5",
            16834: "f4d1007d85556236ef655fde402275c612c22ea7efc73f67c37f7bf4cb3709fd",
            16835: "06b73518d9cf4e348054d72306015de62de832df9425c575600c817fb29393a4",
            16836: "8a1c99fd09ab4bd9d34f52f1be3f5ab32b14c515c8d21069db8d66a29b9570e4",
            16839: "b1df4e9f8174cab4a6a720750699141468051a9ec4fc0869f998d88f28ee1ef5",
            16842: "17573523ce8f7f61add6617beb0ab1fbf95f856624a86fab5eef87ea01be75d3",
            16876: "ab05216264fbde01e4071cfcff2954e8e5ecf0f48de8c2c1734ced1975e09a4f",
            16877: "d018f2b02075bd4b87220770430730bf20976df90a0a85ddb1b1f10c35cb514a",
            16879: "fa2530f84e59b3fb635d1a2b10ac6e72e003252dfacf7c2eb47e66d3be5b3eaf",
            16881: "55cd0d7fd9b621fb42fc05cba1bef069c17a900a2dd2c17dfde61f024b559239",
            16882: "ca7ea0f0527fec2b161cd92ebaa2ff868f708d4fe94540e94bd75f7e881d35dc",
            16884: "cc7b2f05759d2b349ab791b8e1461aea9606fe89bf5726b37d4f5b6bf0161f36"
        ],
        referenceObligations: []
    )
}


extension BundleRuleAttributionCatalog {
    private static let healthConnect = Profile(
        identity: [
            "org.grovealliance.fhir.health-connect#0.10.0",
            "https://grovealliance.org/fhir/health-connect/StructureDefinition/health-connect-conversion-provenance",
            "0.10.0"
        ],
        effectiveRuleCount: 457,
        effectiveReferenceCount: 117,
        fingerprints: [
            1478: "c95d4be65ddf2d5b4f7d2423cfd52f6d4f70e4670c3edf298967aa680a6d8d42",
            1479: "16a6ee1b535f61659a3599728936d99872b6b3dc7d1bbc1b695c1c894b4477da",
            1694: "23ace7c104d05b065eab3ebc11305f22aab76e1f2eaee47adf98999fbcd8d846",
            1770: "3a9c126345b02c0b9cf7e8fc19662f44113fc050427da668e8c89974ba0d93bf"
        ],
        referenceObligations: [
            .init(
                element: "Provenance.agent:assembler.who",
                typeRule: .init(id: 1665, fingerprint: "a10a7aee98e21ceab783710aa26a67e89fd5c1e91907ed319b2330efd207f739"),
                references: [
                    .init(
                        id: 396,
                        canonical: "https://grovealliance.org/fhir/mobile/StructureDefinition/grove-application-device",
                        fingerprint: "b3ee0e45246acbf2d97911693c626fc5925f6ca13c37ab29d285b8f5cfecb383",
                        resolution: "resolved"
                    )
                ]
            ),
            .init(
                element: "Provenance.target",
                typeRule: .init(id: 1540, fingerprint: "12583f4b4671f32aea0c5c2718dadb02de025f78dd0c9c083c0140a55dc98bef"),
                references: [
                    .init(
                        id: 471,
                        canonical: "https://grovealliance.org/fhir/health-connect/StructureDefinition/health-connect-observation",
                        fingerprint: "a55bd90224f94029de0a214ea0245995571e95658b555d623c685248371b3ef3",
                        resolution: "resolved"
                    ),
                    .init(
                        id: 472,
                        canonical: "https://grovealliance.org/fhir/health-connect/StructureDefinition/health-connect-specimen",
                        fingerprint: "32a1f1127f6c7899876d78046ebd1d4db14a56f9ff764d30befa2208ab6bff2d",
                        resolution: "resolved"
                    )
                ]
            )
        ]
    )
}


extension BundleRuleAttributionCatalog {
    private static let healthKit = Profile(
        identity: [
            "org.grovealliance.fhir.healthkit#0.10.0",
            "https://grovealliance.org/fhir/healthkit/StructureDefinition/healthkit-conversion-provenance",
            "0.10.0"
        ],
        effectiveRuleCount: 348,
        effectiveReferenceCount: 96,
        fingerprints: [
            1478: "2523b77928ba50667d8be41c3129e756285d41828e60cc769be57035a0248e79",
            1479: "e93af59d210d7d1fced3d8d22a86c7e73cab1688f35b3cc1fd7271c3dade081f",
            1652: "447d3adbe0b89fd2ea10739323ba7265eacdc6b1df52275cada275fd699632fa",
            1694: "ec17f9e366b77498a5dbed76a18fba57bbaa1d2a35955cbc8fe4b30a0cb1f1b1",
            1700: "570e2e9a4afa20ac24d8d320660086b034d80a051617e7d43e5d511aabf75604",
            1770: "237e9b59e8667b0f669d1a9f9c60a9265c4c7ecff7a77439ad9a8467c89b7056"
        ],
        referenceObligations: [
            .init(
                element: "Provenance.agent:assembler.who",
                typeRule: .init(id: 1665, fingerprint: "ea2a3a811d3dcc918b498ee9621399293fc61e391d1ef1ee2b832a2852048d38"),
                references: [
                    .init(
                        id: 396,
                        canonical: "https://grovealliance.org/fhir/mobile/StructureDefinition/grove-application-device",
                        fingerprint: "34ab95676b56a6920c492530b0102b3ebd5efba65c78d641d188eec073775e47",
                        resolution: "resolved"
                    )
                ]
            ),
            .init(
                element: "Provenance.target",
                typeRule: .init(id: 13009, fingerprint: "c05464cc34dc8616df57c90fe422337b0e17de6ac3be9351588d464ee62cb9fd"),
                references: [
                    .init(
                        id: 3426,
                        canonical: "https://grovealliance.org/fhir/healthkit/StructureDefinition/healthkit-cda-document",
                        fingerprint: "e819cf02d57f766f3e780f45b90f38bee1541a5d0dae02669fe0587e3d09b601",
                        resolution: "resolved"
                    ),
                    .init(
                        id: 3427,
                        canonical: "https://grovealliance.org/fhir/healthkit/StructureDefinition/healthkit-clinical-record-attachment",
                        fingerprint: "19243d76d7acbc3c90ed6413a2b3365b33f2f92bc086718557be53fa9619af70",
                        resolution: "resolved"
                    ),
                    .init(
                        id: 3428,
                        canonical: "https://grovealliance.org/fhir/healthkit/StructureDefinition/healthkit-clinical-record-document",
                        fingerprint: "5d91746bf0a4e8e74e88bb3f8aea130f0d98452e078fdf030a76726d302fc587",
                        resolution: "resolved"
                    ),
                    .init(
                        id: 3429,
                        canonical: "https://grovealliance.org/fhir/healthkit/StructureDefinition/healthkit-medication-dose-event",
                        fingerprint: "09f379d4df5be3413e65069cb6e75c28413cb2c3c528913b1a700caaacb141c2",
                        resolution: "resolved"
                    ),
                    .init(
                        id: 3430,
                        canonical: "https://grovealliance.org/fhir/healthkit/StructureDefinition/healthkit-observation",
                        fingerprint: "ba40cfe7f6090c4d485cd839939098ca56b6c642e295b12eb4613bb1624fd47a",
                        resolution: "resolved"
                    ),
                    .init(
                        id: 3431,
                        canonical: "https://grovealliance.org/fhir/healthkit/StructureDefinition/healthkit-recording-document",
                        fingerprint: "fd997bbd816b71336acaa3952a05e5623f234b924508b0c09c46113a82234f83",
                        resolution: "resolved"
                    ),
                    .init(
                        id: 3432,
                        canonical: "https://grovealliance.org/fhir/healthkit/StructureDefinition/healthkit-user-annotated-medication",
                        fingerprint: "1ae588bd8e8a1e7ab8dcd239d3bfbef32723d27d879a419ac994b037c6e43703",
                        resolution: "resolved"
                    ),
                    .init(
                        id: 3433,
                        canonical: "https://grovealliance.org/fhir/healthkit/StructureDefinition/healthkit-vision-prescription",
                        fingerprint: "48594041bc768a494f9610203abaeb09cffd1a1ec6379215e3c8a1d6c998f421",
                        resolution: "resolved"
                    )
                ]
            )
        ]
    )
}


extension BundleRuleAttributionCatalog {
    private static let mobile = Profile(
        identity: [
            "org.grovealliance.fhir.mobile#0.10.0",
            "https://grovealliance.org/fhir/mobile/StructureDefinition/grove-mobile-conversion-provenance",
            "0.10.0"
        ],
        effectiveRuleCount: 329,
        effectiveReferenceCount: 90,
        fingerprints: [
            1478: "f42fb8dee8742d181552fd8d72d675faf36c74e43610960a1a533fbed63a7e27",
            1479: "2d649f12e65f0a1174c6c9d48e09e8a6282ae458b3e9bde1c16b04afd915d246",
            1652: "e2720c872d09f2a788e62c599118106d61b5c61808c1531d7b9e51b6f3f27711",
            1694: "783d89b922523c48d10f53e51dfe127d3b93ec5cb9c03798662b2bf20d486ae9",
            1700: "c64de18a13d850cc9e2a244f6f4624771f040e10880d3a89a69277fa3297b8af",
            1770: "1addd7620b153dff80d78da4ae80574ffc13972334edebcb0866c9ffb75d88a8"
        ],
        referenceObligations: [
            .init(
                element: "Provenance.agent:assembler.who",
                typeRule: .init(id: 1665, fingerprint: "29e91ae6e204a1b36f5d3032010197b8b9c20d0944333a69a9cf7d2100ae7f49"),
                references: [
                    .init(
                        id: 396,
                        canonical: "https://grovealliance.org/fhir/mobile/StructureDefinition/grove-application-device",
                        fingerprint: "fd43b70f594f3c2ed995f06dfe7a1868e0ecf423c33b60ee3e9e2bcd5af432b4",
                        resolution: "resolved"
                    )
                ]
            ),
            .init(
                element: "Provenance.target",
                typeRule: .init(id: 16640, fingerprint: "091954905fb9248fb37d1e7f779069bbab726a189d0a042b7cabaf9af733b96e"),
                references: [
                    .init(
                        id: 4151,
                        canonical: "http://hl7.org/fhir/StructureDefinition/DocumentReference",
                        fingerprint: "087029ec5bfce0e819bddb0f9ccb365df4ec2b8dda519a5664e6a0a338ab7c33",
                        resolution: "resolved"
                    ),
                    .init(
                        id: 4152,
                        canonical: "http://hl7.org/fhir/StructureDefinition/MedicationAdministration",
                        fingerprint: "90d281b2d833c8faced21072766596a74cb7c6fee673f237c8909409e830dc4a",
                        resolution: "resolved"
                    ),
                    .init(
                        id: 4153,
                        canonical: "http://hl7.org/fhir/StructureDefinition/MedicationStatement",
                        fingerprint: "44f37aa995a6caae2cea5987fb63a9ba68b079ca35140b91b49739bbf7b4b66d",
                        resolution: "resolved"
                    ),
                    .init(
                        id: 4154,
                        canonical: "http://hl7.org/fhir/StructureDefinition/Observation",
                        fingerprint: "e47529621f090cd878891b32ba6042ddf18f3924d14df3a051974d0c2992ef29",
                        resolution: "resolved"
                    ),
                    .init(
                        id: 4155,
                        canonical: "http://hl7.org/fhir/StructureDefinition/Specimen",
                        fingerprint: "24a551db1a64a99c56d265947936c4bba417757c8846974cbaca399c1a9d4f02",
                        resolution: "resolved"
                    ),
                    .init(
                        id: 4156,
                        canonical: "http://hl7.org/fhir/StructureDefinition/VisionPrescription",
                        fingerprint: "3044423eff000cf06c1a6851cee91d5d690be157d7af6e74a5bdb616dd75be9e",
                        resolution: "resolved"
                    )
                ]
            )
        ]
    )
}


extension BundleRuleAttributionCatalog {
    private static let providers = Profile(
        identity: [
            "org.grovealliance.fhir.providers#0.10.0",
            "https://grovealliance.org/fhir/providers/StructureDefinition/providers-conversion-provenance",
            "0.10.0"
        ],
        effectiveRuleCount: 329,
        effectiveReferenceCount: 86,
        fingerprints: [
            1478: "377472cb6edcce26d3b906d52e0e818a6b46ce717ca5886d0c7eaa6f13b920ae",
            1479: "2936c12e31a1bf1727b6c7df224d9f6f90622631f830e66dc5a017cafa7edd0c",
            1652: "80a7bd0e1c1660178a675de0d846820324b8df4566824a7b47f65960ff6a64d2",
            1694: "01a8a8ed0466024e8c16cd062e4ecb953909772ef0ab4b512ce46be6f878336b",
            1700: "e14735fd8a89814b9fd2c8d64fd9c117b72bc77de4ffd36f70025ef435fe8773",
            1770: "e4ed3c870bf44420da3de9bd5982cb7a0d2b67f2452a20c1bf58f841fc2e0616"
        ],
        referenceObligations: [
            .init(
                element: "Provenance.agent:assembler.who",
                typeRule: .init(id: 1665, fingerprint: "782773be9d656b5b6f5c1e134bff3d68cb4bfd11012a588fc8f8c0456a2a8dec"),
                references: [
                    .init(
                        id: 396,
                        canonical: "https://grovealliance.org/fhir/mobile/StructureDefinition/grove-application-device",
                        fingerprint: "dbd04ffb1acd1ee48d21c6f95ec3855d59f01a0c6146af6fad507dd51f175e0a",
                        resolution: "resolved"
                    )
                ]
            ),
            .init(
                element: "Provenance.target",
                typeRule: .init(id: 19182, fingerprint: "70cdd70893ce8a2a633b640efc8525552cd628011636edf7c5854af86343096d"),
                references: [
                    .init(
                        id: 4618,
                        canonical: "https://grovealliance.org/fhir/providers/StructureDefinition/providers-observation",
                        fingerprint: "d8f8964b41eded935abc0df251f751a7ab9d6d8df95e55d022adc45513075e37",
                        resolution: "resolved"
                    ),
                    .init(
                        id: 4619,
                        canonical: "https://grovealliance.org/fhir/providers/StructureDefinition/providers-recording-document",
                        fingerprint: "34cf5b4bb7def83602d35b8cc64bec017ac22e7c3164114822add6ddf1729531",
                        resolution: "resolved"
                    )
                ]
            )
        ]
    )
}


extension BundleRuleAttributionCatalog {
    private static let sensorKit = Profile(
        identity: [
            "org.grovealliance.fhir.sensorkit#0.10.0",
            "https://grovealliance.org/fhir/sensorkit/StructureDefinition/sensorkit-conversion-provenance",
            "0.10.0"
        ],
        effectiveRuleCount: 465,
        effectiveReferenceCount: 138,
        fingerprints: [
            1478: "462974bb873e62a6480f341509d40186f61f14f3d0d1a4f009a220d1d64a3bf7",
            1479: "3b59469e756afc2f81e35762bbafff2b1fb6d61d2fe2f910a5e6fe5ed04be3ba",
            1694: "7018fecc5641b5581a2fa064801e56e06a175fa1884a19d7c0f4a5b64953efe0",
            1770: "c6c4edb10d6a0ae8a3c79f6741b46005d4518617c96087de98a6cd83cc1e032f"
        ],
        referenceObligations: [
            .init(
                element: "Provenance.agent:assembler.who",
                typeRule: .init(id: 1665, fingerprint: "7ce5135cf83b84c9d912c9352baa2a51d324823237878106c7767f3463a4ba4c"),
                references: [
                    .init(
                        id: 396,
                        canonical: "https://grovealliance.org/fhir/mobile/StructureDefinition/grove-application-device",
                        fingerprint: "e812d459e1a82fd677fbc182308993930ff95792e375a3f5f859f8ab600cbf44",
                        resolution: "resolved"
                    )
                ]
            ),
            .init(
                element: "Provenance.target",
                typeRule: .init(id: 21623, fingerprint: "37f20fcb49cb5a9455845415dc9f0421cd6a9badc69414d0f8c30d89718f51b1"),
                references: [
                    .init(
                        id: 5215,
                        canonical: "https://grovealliance.org/fhir/sensorkit/StructureDefinition/sensorkit-observation",
                        fingerprint: "9d6880b1aa4d7beff2ec77fe3ff549e889eed78e19791f994348af7c6ee2d5ab",
                        resolution: "resolved"
                    ),
                    .init(
                        id: 5216,
                        canonical: "https://grovealliance.org/fhir/sensorkit/StructureDefinition/sensorkit-recording-document",
                        fingerprint: "2dbd8d7310f6cd7be470d62da330674ef7821e030724ebabfd61bec716058ef2",
                        resolution: "resolved"
                    )
                ]
            )
        ]
    )
}
