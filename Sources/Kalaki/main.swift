// Kalaki — thin executable launcher.
// Everything real lives in the KalakiKit library so it can be unit-tested,
// self-tested and snapshot-rendered. Do not add logic to this file.
import KalakiKit

await KalakiLauncher.run(arguments: CommandLine.arguments)
