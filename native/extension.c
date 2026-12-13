#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include "gdextension_interface.h"
#include "onnxruntime_c_api.h"
#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#else
#include <dlfcn.h>
#endif
extern char *gem_call(const char *);
extern void gem_free(char *);
static const OrtApi *api;
static OrtEnv *env;
static OrtMemoryInfo *mem;
static OrtSession *sessions[2];
static int count;
static const char *failure="Unable to load ONNX Runtime";
const char *gem_failure(void){return failure;}
#define OK(op) do{ OrtStatus *err=api->op; if(err){failure=api->GetErrorMessage(err);goto fail;} }while(0)
uintptr_t start_model(const unsigned char *bytes,size_t len){
    OrtSessionOptions *opts=NULL;
    OrtSession *session=NULL;
    if(!api){
        typedef const OrtApiBase *(ORT_API_CALL *GetApiBaseFn)(void);
#ifdef _WIN32
        HMODULE h=LoadLibraryA("onnxruntime.dll");
        GetApiBaseFn get=h?(GetApiBaseFn)GetProcAddress(h,"OrtGetApiBase"):NULL;
#else
        GetApiBaseFn get=OrtGetApiBase;
#endif
        if(!get||!(api=get()->GetApi(ORT_API_VERSION)))return 0;
    }
    if(!env)OK(CreateEnv(ORT_LOGGING_LEVEL_ERROR,"Gem",&env));
    if(!mem)OK(CreateCpuMemoryInfo(OrtArenaAllocator,OrtMemTypeDefault,&mem));
    OK(CreateSessionOptions(&opts));
    OK(SetIntraOpNumThreads(opts,1));
    OK(SetInterOpNumThreads(opts,1));
    OK(SetSessionGraphOptimizationLevel(opts,ORT_ENABLE_ALL));
    OK(CreateSessionFromArray(env,bytes,len,opts,&session));
    sessions[count++]=session;
fail:
    if(opts)api->ReleaseSessionOptions(opts);
    return (uintptr_t)session;
}
int predict(uintptr_t model,float *data,float *out){
    int rc=-1;
    int64_t shape[]={1,31,48}, policy[]={1,81},value[]={1,2};
    const char *inputs[]={"x"}, *outputs[]={"p","v"};
    OrtValue *input=NULL,*result[]={NULL,NULL};
    OK(CreateTensorWithDataAsOrtValue(mem,data,31*48*4,shape,3,ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT,&input));
    OK(CreateTensorWithDataAsOrtValue(mem,out,81*4,policy,2,ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT,&result[0]));
    OK(CreateTensorWithDataAsOrtValue(mem,out+81,2*4,value,2,ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT,&result[1]));
    OK(Run((OrtSession*)model,NULL,inputs,(const OrtValue*const*)&input,1,outputs,2,result));
    rc=0;
fail:
    if(input)api->ReleaseValue(input);
    if(result[0])api->ReleaseValue(result[0]);
    if(result[1])api->ReleaseValue(result[1]);
    return rc;
}
static GDExtensionInterfaceGetProcAddress getproc;
static GDExtensionClassLibraryPtr lib;
static GDExtensionInterfaceStringNewWithUtf8Chars makenew;
static GDExtensionInterfaceStringToUtf8Chars to_utf;
static GDExtensionPtrDestructor drop_str,drop_name;
static GDExtensionVariantFromTypeConstructorFunc wrap;
static GDExtensionTypeFromVariantConstructorFunc unwrap;
static void *class_name;
#define GET(type,name) ((GDExtensionInterface##type)getproc(name))
static void run_string(const void *input,void *ret){
    int64_t n=to_utf(input,NULL,0);
    char *buf=(n>0 && n<1048576)?(char*)malloc((size_t)n+1):NULL;
    if(!buf){makenew(ret,"{}");return;}
    to_utf(input,buf,n);buf[n]=0;
    char *out=gem_call(buf);
    makenew(ret,out);
    gem_free(out);free(buf);
}
static void invoke(void *userdata,void *instance,const void *const *args,int64_t argc,void *ret,GDExtensionCallError *err){
    if(argc!=1 || GET(VariantGetType,"variant_get_type")(args[0])!=GDEXTENSION_VARIANT_TYPE_STRING){
        err->error=GDEXTENSION_CALL_ERROR_INVALID_ARGUMENT;return;
    }
    void *input=NULL,*output=NULL;
    unwrap(&input,(void*)args[0]);
    run_string(&input,&output);
    wrap(ret,&output);
    drop_str(&input);drop_str(&output);
    err->error=GDEXTENSION_CALL_OK;
}
static void fast_call(void *userdata,void *instance,const void *const *args,void *ret){
    void *tmp=NULL;
    run_string(args[0],&tmp);
    drop_str(ret);*(void**)ret=tmp;
}
static void noop(void *userdata,void *instance){}
static void init(void *userdata,GDExtensionInitializationLevel stage){
    if(stage!=GDEXTENSION_INITIALIZATION_SCENE)return;
    void *parent=NULL,*method=NULL,*arg=NULL,*empty=NULL,*missing=NULL;
    GDExtensionInterfaceStringNameNewWithLatin1Chars name=GET(StringNameNewWithLatin1Chars,"string_name_new_with_latin1_chars");
    makenew=GET(StringNewWithUtf8Chars,"string_new_with_utf8_chars");
    to_utf=GET(StringToUtf8Chars,"string_to_utf8_chars");
    wrap=GET(GetVariantFromTypeConstructor,"get_variant_from_type_constructor")(GDEXTENSION_VARIANT_TYPE_STRING);
    unwrap=GET(GetVariantToTypeConstructor,"get_variant_to_type_constructor")(GDEXTENSION_VARIANT_TYPE_STRING);
    drop_str=GET(VariantGetPtrDestructor,"variant_get_ptr_destructor")(GDEXTENSION_VARIANT_TYPE_STRING);
    drop_name=GET(VariantGetPtrDestructor,"variant_get_ptr_destructor")(GDEXTENSION_VARIANT_TYPE_STRING_NAME);
    name(&class_name,"GemEngine",0);name(&parent,"Object",0);name(&method,"query",0);name(&arg,"text",0);
    name(&empty,"",0);makenew(&missing,"");
    GDExtensionClassCreationInfo6 cls={0};
    cls.is_abstract=1;cls.is_exposed=1;cls.free_instance_func=noop;
    GET(ClassdbRegisterExtensionClass6,"classdb_register_extension_class6")(lib,&class_name,&parent,&cls);
    GDExtensionPropertyInfo param={GDEXTENSION_VARIANT_TYPE_STRING,&arg,&empty,0,&missing,6};
    GDExtensionPropertyInfo result=param;result.name=&empty;
    GDExtensionClassMethodArgumentMetadata meta=GDEXTENSION_METHOD_ARGUMENT_METADATA_NONE;
    GDExtensionClassMethodInfo info={0};
    info.name=&method;info.call_func=invoke;info.ptrcall_func=fast_call;
    info.method_flags=GDEXTENSION_METHOD_FLAG_NORMAL|GDEXTENSION_METHOD_FLAG_STATIC;
    info.has_return_value=1;info.return_value_info=&result;
    info.argument_count=1;info.arguments_info=&param;info.arguments_metadata=&meta;
    GET(ClassdbRegisterExtensionClassMethod,"classdb_register_extension_class_method")(lib,&class_name,&info);
    drop_name(&parent);drop_name(&method);drop_name(&arg);drop_name(&empty);drop_str(&missing);
}
static void end(void *userdata,GDExtensionInitializationLevel stage){
    if(stage!=GDEXTENSION_INITIALIZATION_SCENE)return;
    GET(ClassdbUnregisterExtensionClass,"classdb_unregister_extension_class")(lib,&class_name);
    drop_name(&class_name);
    for(int i=0;i<count;i++)api->ReleaseSession(sessions[i]);
    if(mem)api->ReleaseMemoryInfo(mem);
    if(env)api->ReleaseEnv(env);
}
GDExtensionBool gd_start(GDExtensionInterfaceGetProcAddress p,GDExtensionClassLibraryPtr l,GDExtensionInitialization *i){
    getproc=p;lib=l;
    i->minimum_initialization_level=GDEXTENSION_INITIALIZATION_SCENE;
    i->initialize=init;i->deinitialize=end;i->userdata=NULL;
    return 1;
}