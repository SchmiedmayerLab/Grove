//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Yams


extension Specification {
    /// Removes the JSON request body of an operation that accepts the same schema as multipart form data.
    ///
    /// The multipart types the generator creates are not `Encodable`, so the JSON variant would not compile.
    mutating func removeDuplicateJSONBodies() {
        updateRequestBodies { body in
            body.update("content") { content in
                let json = content["application/json"]?["schema"]?["$ref"]
                if json != nil, json == content["multipart/form-data"]?["schema"]?["$ref"] {
                    content["application/json"] = nil
                }
            }
        }
    }

    /// Marks multipart request bodies as required, as the generator skips optional ones.
    mutating func requireMultipartBodies() {
        updateRequestBodies { body in
            if body["content"]?["multipart/form-data"] != nil, body["required"]?.isTrue != true {
                body["required"] = "true"
            }
        }
    }

    private mutating func updateRequestBodies(_ transform: (inout Node.Mapping) -> Void) {
        root.mapping?.update("paths") { paths in
            paths.transformValues { path in
                for method in ["get", "post", "put", "patch", "delete"] {
                    path.mapping?.update(method) { $0.update("requestBody", transform) }
                }
            }
        }
    }
}
