/*
    This source file is part of Rixof (Rigs of Rods Godot port).
    AngelScript VM for missions and map scripts; see RoRScriptEngine.h.
*/

#include "RoRScriptEngine.h"

#include <angelscript.h>
#include "scriptarray/scriptarray.h"
#include "scriptmath/scriptmath.h"
#include "scriptmath3d/scriptmath3d.h"
#include "scriptstdstring/scriptstdstring.h"

#include <godot_cpp/classes/time.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/core/object.hpp>
#include <godot_cpp/variant/utility_functions.hpp>

#include <new>

namespace {

void as_message_cb(const asSMessageInfo* msg, void* param)
{
    static_cast<godot::RoRScriptEngine*>(param)->on_message(msg);
}

void as_dispatch(asIScriptGeneric* gen)
{
    auto* self = static_cast<godot::RoRScriptEngine*>(gen->GetEngine()->GetUserData());
    if (self)
        self->dispatch(gen);
}

void as_line_cb(asIScriptContext* ctx, void* param)
{
    // A script stuck in a loop must not freeze the game: abort it after its time budget.
    if (static_cast<godot::RoRScriptEngine*>(param)->over_budget())
        ctx->Abort();
}

// min / max / clamp for scripts (the SDK math add-on has none).
void as_fmin(asIScriptGeneric* g) { float a = g->GetArgFloat(0), b = g->GetArgFloat(1); g->SetReturnFloat(a < b ? a : b); }
void as_fmax(asIScriptGeneric* g) { float a = g->GetArgFloat(0), b = g->GetArgFloat(1); g->SetReturnFloat(a > b ? a : b); }
void as_fclamp(asIScriptGeneric* g)
{
    float v = g->GetArgFloat(0), lo = g->GetArgFloat(1), hi = g->GetArgFloat(2);
    g->SetReturnFloat(v < lo ? lo : (v > hi ? hi : v));
}
void as_imin(asIScriptGeneric* g) { int a = (int)g->GetArgDWord(0), b = (int)g->GetArgDWord(1); g->SetReturnDWord((asDWORD)(a < b ? a : b)); }
void as_imax(asIScriptGeneric* g) { int a = (int)g->GetArgDWord(0), b = (int)g->GetArgDWord(1); g->SetReturnDWord((asDWORD)(a > b ? a : b)); }
void as_iclamp(asIScriptGeneric* g)
{
    int v = (int)g->GetArgDWord(0), lo = (int)g->GetArgDWord(1), hi = (int)g->GetArgDWord(2);
    g->SetReturnDWord((asDWORD)(v < lo ? lo : (v > hi ? hi : v)));
}

uint64_t now_us()
{
    return godot::Time::get_singleton()->get_ticks_usec();
}

godot::String to_gd(const std::string& s)
{
    return godot::String::utf8(s.c_str(), (int64_t)s.size());
}

std::string to_std(const godot::String& s)
{
    godot::CharString cs = s.utf8();
    return std::string(cs.get_data(), (size_t)cs.length());
}

} // namespace

namespace godot {

void RoRScriptEngine::_bind_methods()
{
    ClassDB::bind_method(D_METHOD("set_host", "host"), &RoRScriptEngine::set_host);
    ClassDB::bind_method(D_METHOD("bind", "declaration", "method"), &RoRScriptEngine::bind);
    ClassDB::bind_method(D_METHOD("compile", "module_name", "source"), &RoRScriptEngine::compile);
    ClassDB::bind_method(D_METHOD("has_function", "name"), &RoRScriptEngine::has_function);
    ClassDB::bind_method(D_METHOD("call_function", "name", "args"), &RoRScriptEngine::call_function, DEFVAL(Array()));
    ClassDB::bind_method(D_METHOD("get_messages"), &RoRScriptEngine::get_messages);
    ClassDB::bind_method(D_METHOD("clear_messages"), &RoRScriptEngine::clear_messages);
    ClassDB::bind_method(D_METHOD("get_last_error"), &RoRScriptEngine::get_last_error);
    ClassDB::bind_method(D_METHOD("set_budget_ms", "ms"), &RoRScriptEngine::set_budget_ms);
    ClassDB::bind_method(D_METHOD("get_budget_ms"), &RoRScriptEngine::get_budget_ms);
    ClassDB::bind_method(D_METHOD("is_compiled"), &RoRScriptEngine::is_compiled);
}

RoRScriptEngine::RoRScriptEngine()
{
    m_engine = asCreateScriptEngine();
    if (!m_engine) {
        m_last_error = "AngelScript engine could not be created";
        return;
    }
    m_engine->SetUserData(this);
    m_engine->SetMessageCallback(asFUNCTION(as_message_cb), this, asCALL_CDECL);
    m_engine->SetEngineProperty(asEP_DISALLOW_GLOBAL_VARS, false);
    m_engine->SetEngineProperty(asEP_MAX_CALL_STACK_SIZE, 1024);
    RegisterStdString(m_engine);
    RegisterScriptArray(m_engine, true);
    RegisterStdStringUtils(m_engine);
    RegisterScriptMath(m_engine);
    RegisterScriptMath3D(m_engine);
    m_engine->RegisterGlobalFunction("float min(float, float)", asFUNCTION(as_fmin), asCALL_GENERIC);
    m_engine->RegisterGlobalFunction("float max(float, float)", asFUNCTION(as_fmax), asCALL_GENERIC);
    m_engine->RegisterGlobalFunction("float clamp(float, float, float)", asFUNCTION(as_fclamp), asCALL_GENERIC);
    m_engine->RegisterGlobalFunction("int min(int, int)", asFUNCTION(as_imin), asCALL_GENERIC);
    m_engine->RegisterGlobalFunction("int max(int, int)", asFUNCTION(as_imax), asCALL_GENERIC);
    m_engine->RegisterGlobalFunction("int clamp(int, int, int)", asFUNCTION(as_iclamp), asCALL_GENERIC);
    m_string_type = m_engine->GetTypeIdByDecl("string");
    m_vector3_type = m_engine->GetTypeIdByDecl("vector3");
    m_array_vec3_type = m_engine->GetTypeIdByDecl("array<vector3>");
    m_array_string_type = m_engine->GetTypeIdByDecl("array<string>");
    m_ctx = m_engine->CreateContext();
    if (m_ctx)
        m_ctx->SetLineCallback(asFUNCTION(as_line_cb), this, asCALL_CDECL);
}

RoRScriptEngine::~RoRScriptEngine()
{
    if (m_ctx)
        m_ctx->Release();
    if (m_engine)
        m_engine->ShutDownAndRelease();
    for (Binding* b : m_bindings)
        delete b;
}

void RoRScriptEngine::set_host(Object* host)
{
    m_host_id = host ? host->get_instance_id() : 0;
}

bool RoRScriptEngine::type_supported(int type_id, bool as_return) const
{
    if (type_id == asTYPEID_VOID)
        return as_return;
    if (type_id >= asTYPEID_BOOL && type_id <= asTYPEID_DOUBLE)
        return true;
    if (type_id == m_string_type || type_id == m_vector3_type)
        return true;
    int base = type_id & ~asTYPEID_OBJHANDLE;
    if (base == m_array_vec3_type || base == m_array_string_type)
        return true;
    return false;
}

bool RoRScriptEngine::bind(const String& declaration, const String& method)
{
    if (!m_engine)
        return false;
    Binding* b = new Binding();
    b->method = to_std(method);
    int r = m_engine->RegisterGlobalFunction(to_std(declaration).c_str(), asFUNCTION(as_dispatch), asCALL_GENERIC, b);
    if (r < 0) {
        delete b;
        m_messages.push_back("bind failed: " + declaration);
        return false;
    }
    b->func_id = r;
    asIScriptFunction* f = m_engine->GetFunctionById(r);
    bool ok = f && type_supported(f->GetReturnTypeId(), true);
    for (asUINT i = 0; f && i < f->GetParamCount(); i++) {
        int tid = 0;
        f->GetParam(i, &tid);
        ok = ok && type_supported(tid, false);
    }
    if (!ok)
        m_messages.push_back("bind: unsupported type in " + declaration);
    m_bindings.push_back(b);
    return ok;
}

Variant RoRScriptEngine::to_variant(int type_id, void* addr) const
{
    if (!addr)
        return Variant();
    switch (type_id) {
    case asTYPEID_BOOL: return *(bool*)addr;
    case asTYPEID_INT8: return (int64_t) * (int8_t*)addr;
    case asTYPEID_INT16: return (int64_t) * (int16_t*)addr;
    case asTYPEID_INT32: return (int64_t) * (int32_t*)addr;
    case asTYPEID_INT64: return (int64_t) * (int64_t*)addr;
    case asTYPEID_UINT8: return (int64_t) * (uint8_t*)addr;
    case asTYPEID_UINT16: return (int64_t) * (uint16_t*)addr;
    case asTYPEID_UINT32: return (int64_t) * (uint32_t*)addr;
    case asTYPEID_UINT64: return (int64_t) * (uint64_t*)addr;
    case asTYPEID_FLOAT: return (double)*(float*)addr;
    case asTYPEID_DOUBLE: return *(double*)addr;
    default: break;
    }
    if (type_id == m_string_type)
        return to_gd(*(std::string*)addr);
    if (type_id == m_vector3_type) {
        const ::Vector3* v = (const ::Vector3*)addr;
        return godot::Vector3(v->x, v->y, v->z);
    }
    int base = type_id & ~asTYPEID_OBJHANDLE;
    if (base == m_array_vec3_type || base == m_array_string_type) {
        CScriptArray* arr = (type_id & asTYPEID_OBJHANDLE) ? *(CScriptArray**)addr : (CScriptArray*)addr;
        Array out;
        if (!arr)
            return out;
        for (asUINT i = 0; i < arr->GetSize(); i++)
            out.push_back(to_variant(base == m_array_vec3_type ? m_vector3_type : m_string_type, arr->At(i)));
        return out;
    }
    return Variant();
}

bool RoRScriptEngine::from_variant(const Variant& v, int type_id, void* addr) const
{
    switch (type_id) {
    case asTYPEID_BOOL: *(bool*)addr = (bool)v; return true;
    case asTYPEID_INT8: *(int8_t*)addr = (int8_t)(int64_t)v; return true;
    case asTYPEID_INT16: *(int16_t*)addr = (int16_t)(int64_t)v; return true;
    case asTYPEID_INT32: *(int32_t*)addr = (int32_t)(int64_t)v; return true;
    case asTYPEID_INT64: *(int64_t*)addr = (int64_t)v; return true;
    case asTYPEID_UINT8: *(uint8_t*)addr = (uint8_t)(int64_t)v; return true;
    case asTYPEID_UINT16: *(uint16_t*)addr = (uint16_t)(int64_t)v; return true;
    case asTYPEID_UINT32: *(uint32_t*)addr = (uint32_t)(int64_t)v; return true;
    case asTYPEID_UINT64: *(uint64_t*)addr = (uint64_t)(int64_t)v; return true;
    case asTYPEID_FLOAT: *(float*)addr = (float)(double)v; return true;
    case asTYPEID_DOUBLE: *(double*)addr = (double)v; return true;
    default: break;
    }
    if (type_id == m_string_type) {
        *(std::string*)addr = to_std(v.stringify());
        return true;
    }
    if (type_id == m_vector3_type) {
        godot::Vector3 g = v.get_type() == Variant::VECTOR3 ? (godot::Vector3)v : godot::Vector3();
        ::Vector3* o = (::Vector3*)addr;
        o->x = g.x; o->y = g.y; o->z = g.z;
        return true;
    }
    return false;
}

void RoRScriptEngine::dispatch(asIScriptGeneric* gen)
{
    Binding* b = static_cast<Binding*>(gen->GetAuxiliary());
    asIScriptFunction* f = gen->GetFunction();
    Object* host = m_host_id ? ObjectDB::get_instance(ObjectID(m_host_id)) : nullptr;
    Array args;
    for (asUINT i = 0; i < f->GetParamCount(); i++) {
        int tid = 0;
        asDWORD flags = 0;
        f->GetParam(i, &tid, &flags);
        void* addr = nullptr;
        if (tid & asTYPEID_OBJHANDLE)
            addr = gen->GetAddressOfArg(i);           // pointer to the handle
        else if (flags & asTM_INOUTREF)
            addr = gen->GetArgAddress(i);
        else if (tid & asTYPEID_MASK_OBJECT)
            addr = gen->GetArgObject(i);
        else
            addr = gen->GetAddressOfArg(i);
        args.push_back(to_variant(tid, addr));
    }
    Variant ret;
    if (host)
        ret = host->callv(StringName(b->method.c_str()), args);
    int rt = f->GetReturnTypeId();
    if (rt == asTYPEID_VOID)
        return;
    switch (rt) {
    case asTYPEID_BOOL: gen->SetReturnByte((bool)ret ? 1 : 0); return;
    case asTYPEID_INT8: case asTYPEID_UINT8: gen->SetReturnByte((asBYTE)(int64_t)ret); return;
    case asTYPEID_INT16: case asTYPEID_UINT16: gen->SetReturnWord((asWORD)(int64_t)ret); return;
    case asTYPEID_INT32: case asTYPEID_UINT32: gen->SetReturnDWord((asDWORD)(int32_t)(int64_t)ret); return;
    case asTYPEID_INT64: case asTYPEID_UINT64: gen->SetReturnQWord((asQWORD)(int64_t)ret); return;
    case asTYPEID_FLOAT: gen->SetReturnFloat((float)(double)ret); return;
    case asTYPEID_DOUBLE: gen->SetReturnDouble((double)ret); return;
    default: break;
    }
    if (rt == m_string_type) {
        std::string s = to_std(ret.stringify());
        gen->SetReturnObject(&s);
        return;
    }
    if (rt == m_vector3_type) {
        ::Vector3 v;
        from_variant(ret, m_vector3_type, &v);
        gen->SetReturnObject(&v);
        return;
    }
    int base = rt & ~asTYPEID_OBJHANDLE;
    if (base == m_array_vec3_type || base == m_array_string_type) {
        Array src = ret.get_type() == Variant::ARRAY ? (Array)ret : Array();
        asITypeInfo* ti = m_engine->GetTypeInfoById(base);
        CScriptArray* arr = CScriptArray::Create(ti, (asUINT)src.size());
        int elem = base == m_array_vec3_type ? m_vector3_type : m_string_type;
        for (int64_t i = 0; i < src.size(); i++)
            from_variant(src[i], elem, arr->At((asUINT)i));
        gen->SetReturnObject(arr);   // takes its own reference
        arr->Release();
        return;
    }
}

void RoRScriptEngine::on_message(const asSMessageInfo* msg)
{
    const char* kind = msg->type == asMSGTYPE_ERROR ? "ERROR" : (msg->type == asMSGTYPE_WARNING ? "WARN" : "INFO");
    String line = String(kind) + " " + String::utf8(msg->section ? msg->section : "") + ":" + String::num_int64(msg->row)
        + ":" + String::num_int64(msg->col) + " " + String::utf8(msg->message ? msg->message : "");
    m_messages.push_back(line);
    if (msg->type == asMSGTYPE_ERROR && m_last_error.is_empty())
        m_last_error = line;
}

bool RoRScriptEngine::compile(const String& module_name, const String& source)
{
    if (!m_engine)
        return false;
    m_last_error = "";
    if (m_module) {
        m_module->Discard();
        m_module = nullptr;
    }
    std::string name = to_std(module_name);
    std::string src = to_std(source);
    m_module = m_engine->GetModule(name.c_str(), asGM_ALWAYS_CREATE);
    if (m_module->AddScriptSection(name.c_str(), src.c_str(), src.size()) < 0 || m_module->Build() < 0) {
        if (m_last_error.is_empty())
            m_last_error = "Build failed";
        m_module->Discard();
        m_module = nullptr;
        return false;
    }
    return true;
}

bool RoRScriptEngine::is_compiled() const
{
    return m_module != nullptr;
}

bool RoRScriptEngine::has_function(const String& name) const
{
    return m_module && m_module->GetFunctionByName(to_std(name).c_str()) != nullptr;
}

bool RoRScriptEngine::over_budget() const
{
    return m_budget_ms > 0 && now_us() - m_call_start_us > (uint64_t)m_budget_ms * 1000ull;
}

Variant RoRScriptEngine::call_function(const String& name, const Array& args)
{
    if (!m_module || !m_ctx)
        return Variant();
    asIScriptFunction* f = m_module->GetFunctionByName(to_std(name).c_str());
    if (!f)
        return Variant();
    // A host function may call back into the script (e.g. a checkpoint reached while the
    // script itself moves the car): keep the running call and nest a new one.
    bool nested = m_ctx->GetState() == asEXECUTION_ACTIVE;
    if (nested) {
        if (m_depth > 8 || m_ctx->PushState() < 0)
            return Variant();
    } else {
        m_call_start_us = now_us();
    }
    m_depth++;
    Variant result;
    std::vector<std::string*> strs;
    std::vector<::Vector3*> vecs;
    if (m_ctx->Prepare(f) >= 0) {
        for (asUINT i = 0; i < f->GetParamCount(); i++) {
            int tid = 0;
            asDWORD flags = 0;
            f->GetParam(i, &tid, &flags);
            Variant a = i < (asUINT)args.size() ? args[i] : Variant();
            switch (tid) {
            case asTYPEID_BOOL: m_ctx->SetArgByte(i, (bool)a ? 1 : 0); continue;
            case asTYPEID_INT8: case asTYPEID_UINT8: m_ctx->SetArgByte(i, (asBYTE)(int64_t)a); continue;
            case asTYPEID_INT16: case asTYPEID_UINT16: m_ctx->SetArgWord(i, (asWORD)(int64_t)a); continue;
            case asTYPEID_INT32: case asTYPEID_UINT32: m_ctx->SetArgDWord(i, (asDWORD)(int32_t)(int64_t)a); continue;
            case asTYPEID_INT64: case asTYPEID_UINT64: m_ctx->SetArgQWord(i, (asQWORD)(int64_t)a); continue;
            case asTYPEID_FLOAT: m_ctx->SetArgFloat(i, (float)(double)a); continue;
            case asTYPEID_DOUBLE: m_ctx->SetArgDouble(i, (double)a); continue;
            default: break;
            }
            void* obj = nullptr;
            if (tid == m_string_type) {
                std::string* s = new std::string(to_std(a.stringify()));
                strs.push_back(s);
                obj = s;
            } else if (tid == m_vector3_type) {
                ::Vector3* v = new ::Vector3();
                from_variant(a, m_vector3_type, v);
                vecs.push_back(v);
                obj = v;
            }
            if (!obj)
                continue;
            if (flags & asTM_INOUTREF)
                m_ctx->SetArgAddress(i, obj);
            else
                m_ctx->SetArgObject(i, obj);
        }
        int r = m_ctx->Execute();
        if (r == asEXECUTION_FINISHED) {
            int rt = f->GetReturnTypeId();
            switch (rt) {
            case asTYPEID_VOID: break;
            case asTYPEID_BOOL: result = m_ctx->GetReturnByte() != 0; break;
            case asTYPEID_INT8: case asTYPEID_UINT8: result = (int64_t)m_ctx->GetReturnByte(); break;
            case asTYPEID_INT16: case asTYPEID_UINT16: result = (int64_t)m_ctx->GetReturnWord(); break;
            case asTYPEID_INT32: result = (int64_t)(int32_t)m_ctx->GetReturnDWord(); break;
            case asTYPEID_UINT32: result = (int64_t)m_ctx->GetReturnDWord(); break;
            case asTYPEID_INT64: case asTYPEID_UINT64: result = (int64_t)m_ctx->GetReturnQWord(); break;
            case asTYPEID_FLOAT: result = (double)m_ctx->GetReturnFloat(); break;
            case asTYPEID_DOUBLE: result = m_ctx->GetReturnDouble(); break;
            default:
                if (rt & asTYPEID_OBJHANDLE)
                    result = to_variant(rt, m_ctx->GetAddressOfReturnValue());
                else if (rt & asTYPEID_MASK_OBJECT)
                    result = to_variant(rt, m_ctx->GetReturnObject());
                break;
            }
        } else if (r == asEXECUTION_EXCEPTION) {
            const asIScriptFunction* ef = m_ctx->GetExceptionFunction();
            m_last_error = String("Script exception: ") + String::utf8(m_ctx->GetExceptionString())
                + " in " + String::utf8(ef ? ef->GetDeclaration() : "?") + " line " + String::num_int64(m_ctx->GetExceptionLineNumber());
            m_messages.push_back(m_last_error);
        } else if (r == asEXECUTION_ABORTED) {
            m_last_error = "Script aborted: " + name + " ran longer than " + String::num_int64(m_budget_ms) + " ms";
            m_messages.push_back(m_last_error);
        }
    }
    if (!nested)
        m_ctx->Unprepare();
    for (std::string* s : strs)
        delete s;
    for (::Vector3* v : vecs)
        delete v;
    m_depth--;
    if (nested)
        m_ctx->PopState();
    return result;
}

PackedStringArray RoRScriptEngine::get_messages() const
{
    return m_messages;
}

void RoRScriptEngine::clear_messages()
{
    m_messages.clear();
    m_last_error = "";
}

String RoRScriptEngine::get_last_error() const
{
    return m_last_error;
}

void RoRScriptEngine::set_budget_ms(int ms)
{
    m_budget_ms = ms;
}

int RoRScriptEngine::get_budget_ms() const
{
    return m_budget_ms;
}

} // namespace godot
