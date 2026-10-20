// Development only: generate wire fixtures using the vendored SDK's protobuf
// encoder. The application and Rust tests do not need Node or this SDK.
const fs = require('node:fs');
const path = require('node:path');
const Module = require('node:module');
const entry = path.resolve(__dirname, '../sdk/vendor/@cursor/sdk/dist/cjs/index.js');
const source = fs.readFileSync(entry, 'utf8');
const marker = ';var o={};i.r(o),i.d(o,{Agent:';
const offset = source.indexOf(marker);
if (offset < 0) throw new Error('Vendored SDK webpack runtime changed; inspect before updating fixtures.');
const fixtureModule = new Module(entry, module);
fixtureModule.filename = entry;
fixtureModule.paths = Module._nodeModulePaths(path.dirname(entry));
fixtureModule._compile(source.slice(0, offset) + ';module.exports=i})();', entry);
const load = fixtureModule.exports;
const types = new Map();
for (const name of Object.keys(load.m).filter(name => name.includes('/generated/agent/v1/') && name.endsWith('_pb.js'))) {
  for (const Type of Object.values(load(name))) {
    if (typeof Type === 'function' && Type.typeName) types.set(Type.typeName.split('.').at(-1), Type);
  }
}
const fixtures = { sdkVersion: '1.0.38' };
function add(name, json) {
  fixtures[name] = Buffer.from(types.get('AgentClientMessage').fromJson(json).toBinary()).toString('hex');
}
add('steering', {conversationAction:{injectContextAction:{injectionId:'inject-1',expectedRunId:'run-1',userContext:{userMessage:{text:'Change direction',messageId:'message-1'}}}}});
fixtures.mediaMessage=Buffer.from(types.get('UserMessage').fromJson({text:'Review',messageId:'media-test',selectedContext:{selectedDocuments:[{data:'JVBERi0xLjc=',mimeType:'application/pdf',uuid:'doc-1',filename:'spec.pdf'}],selectedVideos:[{data:'AAAAAGZ0eXA=',mimeType:'video/mp4',uuid:'vid-1',filename:'demo.mp4',fps:1}]}}).toBinary()).toString('hex');
fixtures.steeringDelivered=Buffer.from(types.get('InteractionUpdate').fromJson({contextInjectionState:{injectionId:'inject-1',state:{delivered:{step:2,deliveryBatchId:'batch-1',deliveredAtMs:'123'}}}}).toBinary()).toString('hex');
add('heartbeat', { clientHeartbeat: {} });
fixtures.requestedModel = Buffer.from(types.get('RequestedModel').fromJson({modelId:'composer-2.5',parameters:[{id:'fast',value:'true'}]}).toBinary()).toString('hex');
fixtures.imageMessage = Buffer.from(types.get('UserMessage').fromJson({text:'Describe',messageId:'image-test',mode:1,selectedContext:{selectedImages:[{data:'aGVsbG8=',uuid:'image-1',mimeType:'image/png'}]}}).toBinary()).toString('hex');
fixtures.questionResponse = Buffer.from(types.get('InteractionResponse').fromJson({id:4,askQuestionInteractionResponse:{result:{success:{answers:[{questionId:'q',selectedOptionIds:['a'],freeformText:'yes'}]}}}}).toBinary()).toString('hex');

add('execClose', { execClientControlMessage: { streamClose: { id: 7 } } });
add('execHeartbeat', { execClientControlMessage: { heartbeat: { id: 7 } } });
add('webSearchApproved', { interactionResponse: { id: 7, webSearchRequestResponse: { approved: {} } } });
add('webFetchRejected', { interactionResponse: { id: 7, webFetchRequestResponse: { rejected: {} } } });
add('shell', { execClientMessage: { id: 7, shellResult: { success: { command: 'echo hello', workingDirectory: '/workspace', stdout: 'hello\n', stderr: '', exitCode: 0, interleavedOutput: 'hello\n' } } } });
add('read', { execClientMessage: { id: 7, readResult: { success: { path: 'a.txt', content: 'hello\n', totalLines: 1, fileSize: '6' } } } });
add('write', { execClientMessage: { id: 7, writeResult: { success: { path: 'a.txt', linesCreated: 1, fileSize: 6, fileContentAfterWrite: 'hello\n' } } } });
for (const [request, result] of [['Read',46],['Bash',47],['Write',49],['Grep',50],['Find',51],['Ls',52]]) {
  add(`pi${request}`, { execClientMessage: { id: 7, [`pi${request}Result`]: { success: { output: 'hello' } } } });
}
const output = path.resolve(__dirname, '../crates/cursor-sdk/tests/fixtures/wire.json');
fs.mkdirSync(path.dirname(output), { recursive: true });
fs.writeFileSync(output, JSON.stringify(fixtures, null, 2) + '\n');
console.log(`Generated ${Object.keys(fixtures).length - 1} fixtures from @cursor/sdk ${fixtures.sdkVersion}`);
