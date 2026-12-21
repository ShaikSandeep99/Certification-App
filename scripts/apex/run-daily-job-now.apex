// Runs the daily automation immediately (for testing). Safe to run more than once a day:
// every send writes a sent-on date, so nothing is sent twice.
System.enqueueJob(new CertHubDailyJob.Runner()); // the Queueable part of the job (CertHubDailyJob itself is Schedulable)
