/*
    This source file is part of Rixof (Rigs of Rods Godot port).

    RoRScriptEngine: an AngelScript virtual machine for missions and map scripts.
    The game (GDScript) owns every feature; scripts reach them through functions the game
    binds by declaration, e.g. bind("vector3 playerPos()", "api_player_pos"). A call from a
    script becomes host.callv("api_player_pos", args) and the result is converted back.
*/

#pragma once

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/packed_string_array.hpp>
#include <godot_cpp/variant/string.hpp>

#include <string>
#include <vector>

class asIScriptEngine;
class asIScriptModule;
class asIScriptContext;
class asIScriptGeneric;
struct asSMessageInfo;

namespace godot {

class RoRScriptEngine : public RefCounted
{
    GDCLASS(RoRScriptEngine, RefCounted)

public:
    RoRScriptEngine();
    ~RoRScriptEngine();

    void set_host(Object* host);
    /// Registers a global script function that calls `method` on the host. Returns false
    /// (and adds a message) when the declaration uses a type the bridge cannot convert.
    bool bind(const String& declaration, const String& method);
    bool compile(const String& module_name, const String& source);
    bool has_function(const String& name) const;
    /// Calls a script function by name; arguments are converted to its parameter types.
    Variant call_function(const String& name, const Array& args);
    PackedStringArray get_messages() const;
    void clear_messages();
    String get_last_error() const;
    void set_budget_ms(int ms);
    int get_budget_ms() const;
    bool is_compiled() const;

    // Internal (called from static AngelScript callbacks)
    void on_message(const asSMessageInfo* msg);
    void dispatch(asIScriptGeneric* gen);
    bool over_budget() const;

protected:
    static void _bind_methods();

private:
    struct Binding {
        std::string method;
        int func_id = -1;
    };

    asIScriptEngine* m_engine = nullptr;
    asIScriptModule* m_module = nullptr;
    asIScriptContext* m_ctx = nullptr;
    uint64_t m_host_id = 0;
    std::vector<Binding*> m_bindings;
    PackedStringArray m_messages;
    String m_last_error;
    int m_budget_ms = 40;
    uint64_t m_call_start_us = 0;
    int m_depth = 0;
    int m_vector3_type = 0;
    int m_string_type = 0;
    int m_array_vec3_type = 0;
    int m_array_string_type = 0;

    Variant to_variant(int type_id, void* addr) const;
    bool from_variant(const Variant& v, int type_id, void* addr) const;
    bool type_supported(int type_id, bool as_return) const;
};

} // namespace godot
