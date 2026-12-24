# Runbooks

Step-by-step guides for the jobs in SchoolBell that are easy to get wrong.

| You want to | Guide |
|---|---|
| Change how a page looks or behaves, or fix a browser spec | [Testing the UI](ui-testing.md) |
| Run the app on your own machine | [Running SchoolBell on your own machine](run-locally.md) |
| Fix the live site, a failed scan or a failed deploy | [Fixing a problem in production](production-problems.md) |
| Change who can sign in, an allowed school, a key or term dates | [Changing production settings](production-settings.md) |
| Change what the AI collects, or how duplicates are found | [Changing what the AI reads from newsletters](ai-extraction.md) |
| Test whether another AI model is good enough | [Comparing AI models](compare-models.md) |
| Rename, remove or restructure saved data | [Breaking data changes in Firestore](breaking-data-change.md) |

For how deploys work and the first-time cloud setup, see [terraform/README.md](../../terraform/README.md). For why things are the way they are, see the [decision records](../adr/README.md).
