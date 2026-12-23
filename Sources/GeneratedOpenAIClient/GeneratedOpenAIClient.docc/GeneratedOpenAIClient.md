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

`openapi.yaml` is OpenAI's specification after a set of transformations that make it usable with
`swift-openapi-generator`. The transformations live in the standalone Swift package
`Tools/OpenAPIPreprocessor`, where each one documents its reason. To import a new version, run these
commands in the root of the repository:

1. Download the specification from a commit of
   [openai/openai-openapi](https://github.com/openai/openai-openapi):

   ```shell
   curl -fL "https://raw.githubusercontent.com/openai/openai-openapi/<commit>/openapi.yaml" -o "$TMPDIR/openapi.yaml"
   ```

2. Transform it into the committed file:

   ```shell
   swift run --package-path Tools/OpenAPIPreprocessor OpenAPIPreprocessor "$TMPDIR/openapi.yaml" Sources/GeneratedOpenAIClient/openapi.yaml
   ```

3. Build the package and run its tests with `Scripts/run-package-tests.sh GroveLLM macOS`. A construct
   that the generator does not support needs a new transformation with a test.

4. Name the commit of the specification in the pull request.

## Topics

### Authentication

- ``RemoteLLMInferenceAuthToken``

### Retrying

- ``RetryPolicy``
- ``RetryableSignal``
- ``DelayPolicy``
