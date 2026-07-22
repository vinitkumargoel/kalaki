// Kalki — thin executable launcher.
// Everything real lives in the KalkiKit library so it can be unit-tested,
// self-tested and snapshot-rendered. Do not add logic to this file.
import KalkiKit

await KalkiLauncher.run(arguments: CommandLine.arguments)
