/* eslint-disable */
// After Begin Command: drop the default stream maps and use the fleet
// overall ffmpeg args set by classify. Execute then runs only those.

module.exports = async (args) => {
  const fc = args.variables.ffmpegCommand;
  if (!fc || !fc.init) {
    throw new Error("ffmpegCommand is not initialized; Begin Command must run first");
  }
  const input = String(args.variables.fleetInputArgs || "").trim();
  const output = String(args.variables.fleetOutputArgs || "").trim();
  if (!output) {
    throw new Error("fleetOutputArgs is empty; classify must run first");
  }
  fc.streams.forEach((stream) => {
    stream.removed = true;
  });
  fc.shouldProcess = true;
  if (input) {
    fc.overallInputArguments.push(...input.split(/\s+/).filter(Boolean));
  }
  fc.overallOuputArguments.push(...output.split(/\s+/).filter(Boolean));
  args.jobLog(`fleet apply input=${fc.overallInputArguments.length} output=${fc.overallOuputArguments.length}`);
  return {
    outputFileObj: args.inputFileObj,
    outputNumber: 1,
    variables: args.variables,
  };
};
