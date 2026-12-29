# ``GeneratedOpenAIClient``

<!--

This source file is part of the Grove open-source project

SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)

SPDX-License-Identifier: MIT

-->

The generated OpenAI API client, with the retry and authentication policy around it.

## Overview

The bulk of this target is generated from the OpenAI OpenAPI specification by
`swift-openapi-generator` and is not documented here — consult the specification instead.

What is hand-written is the policy wrapped around the transport: how a request authenticates, and
what happens when the service answers with a retryable signal.

### Importing a New Specification

`openapi.yaml` is an excerpt of OpenAI's specification that is transformed to be usable with
`swift-openapi-generator`. Its header links to the commit of
[openai/openai-openapi](https://github.com/openai/openai-openapi) that it comes from. The standalone
Swift package `Tools/OpenAPIPreprocessor` creates the file, and documents the reason for each
transformation. To import a new version, run these commands in the root of the repository:

1. Create the file from a commit of openai/openai-openapi, named by its full hash:

   ```shell
   swift run --package-path Tools/OpenAPIPreprocessor OpenAPIPreprocessor <commit> Sources/GeneratedOpenAIClient/openapi.yaml
   ```

2. Build the package and run its tests with `Scripts/run-package-tests.sh GroveLLM macOS`. A construct
   that the generator does not support needs a new transformation with a test.

The file contains the operations in `usedOperations` and the schemas in `usedSchemas` of
`Specification+Selection.swift`, together with everything that these refer to. To use another
operation of the API, add it there and create the file again.

## Topics

### Authentication

- ``RemoteLLMInferenceAuthToken``

### Retrying

- ``RetryPolicy``
- ``RetryableSignal``
- ``DelayPolicy``
