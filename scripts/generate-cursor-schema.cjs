// Development-only reflection export from the pinned SDK. No Node at runtime.
const fs=require('node:fs'), path=require('node:path'), Module=require('node:module');
const entry=path.resolve(__dirname,'../sdk/vendor/@cursor/sdk/dist/cjs/index.js');
const source=fs.readFileSync(entry,'utf8'), marker=';var o={};i.r(o),i.d(o,{Agent:';
const offset=source.indexOf(marker); if(offset<0) throw Error('SDK runtime changed');
const m=new Module(entry,module);m.filename=entry;m.paths=Module._nodeModulePaths(path.dirname(entry));
m._compile(source.slice(0,offset)+';module.exports=i})();',entry);const load=m.exports;
const types=new Map();
for(const name of Object.keys(load.m).filter(n=>n.includes('/generated/agent/v1/')&&n.endsWith('_pb.js')))
 for(const T of Object.values(load(name))) if(typeof T==='function'&&T.typeName)types.set(T.typeName,T);
const schemas={};
function visit(T){if(schemas[T.typeName])return;const fields=[];schemas[T.typeName]=fields;
 for(const f of T.fields.list()){
 const out={no:f.no,name:f.jsonName||f.localName,protoName:f.name,kind:f.kind,repeated:!!f.repeated,optional:!!f.opt};
 if(f.oneof)out.oneof=f.oneof.localName;
 if(f.kind==='message'){out.type=f.T.typeName;visit(f.T);}
 else if(f.kind==='enum'){out.values=Object.fromEntries(f.T.values.map(v=>[v.name,v.no]));}
 else if(f.kind==='scalar'){out.scalar=f.T;}
 else if(f.kind==='map'){out.key=f.K;out.value={kind:f.V.kind};if(f.V.kind==='message'){out.value.type=f.V.T.typeName;visit(f.V.T);}else if(f.V.kind==='scalar'){out.value.scalar=f.V.T;}else{out.value.values=Object.fromEntries(f.V.T.values.map(v=>[v.name,v.no]));}}
 fields.push(out);
 }}
for(const name of ['AgentClientMessage','InteractionUpdate','RequestedModel','UserMessage','InteractionQuery','InteractionResponse','ExecServerMessage','ExecClientMessage','TurnEndedUpdate','ToolCall']){
 const T=[...types.values()].find(T=>T.typeName===`agent.v1.${name}`);if(!T)throw Error(name);visit(T);
}
const dest=path.resolve(__dirname,'../crates/cursor-sdk/src/local/wire-schema.json');
fs.writeFileSync(dest,JSON.stringify({sdkVersion:'1.0.38',messages:schemas})+'\n');
console.log(`Generated ${Object.keys(schemas).length} protobuf schemas`);
