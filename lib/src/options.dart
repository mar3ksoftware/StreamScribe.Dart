// Runtime option resolution (mirrors ScribeSerializerOptions defaults).

import 'errors.dart';
import 'types.dart';

/// Applies defaults: maxArrayLength 1,000,000 and maxDepth 64 (as in .NET).
ResolvedOptions resolveOptions(ScribeOptions? options) => ResolvedOptions(
      maxArrayLength: options?.maxArrayLength ?? defaultMaxArrayLength,
      maxDepth: options?.maxDepth ?? defaultMaxDepth,
    );
