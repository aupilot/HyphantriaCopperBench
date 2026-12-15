#include "PCBClipper.h"
#include "clipper2/clipper.h"
#include <cstdlib>
#include <cstring>
#include <stdexcept>
using namespace Clipper2Lib;
namespace {
Paths64 decode(const int64_t* data, int64_t count) {
    if (!data || count == 0) return {};
    int64_t pos = 1;
    if (data[0] < 0 || data[0] > count) throw std::runtime_error("Invalid ring count");
    Paths64 paths;
    for (int64_t ring = 0; ring < data[0]; ++ring) {
        if (pos >= count) throw std::runtime_error("Missing ring");
        auto n = data[pos++];
        if (n < 0 || n > (count-pos)/2) throw std::runtime_error("Invalid ring");
        Path64 p;
        for (int64_t i=0; i<n; ++i) { auto x=data[pos++]; auto y=data[pos++]; p.emplace_back(x,y); }
        paths.push_back(std::move(p));
    }
    if (pos != count) throw std::runtime_error("Trailing coordinates");
    return paths;
}
void ring(std::vector<int64_t>& out, const Path64& path, int64_t region) {
    ++out[0]; out.push_back(region); out.push_back(path.size());
    for (const auto& p:path) { out.push_back(p.x); out.push_back(p.y); }
}
void visit(std::vector<int64_t>& out, const PolyPath64& node, int64_t& region) {
    for (const auto& child:node) {
        if (!child->IsHole()) {
            auto id=region++; ring(out,child->Polygon(),id);
            for (const auto& hole:*child) ring(out,hole->Polygon(),id);
        }
        visit(out,*child,region);
    }
}
}
HPGeometryResult hp_geometry(int32_t op, const int64_t* a, int64_t na, const int64_t* b, int64_t nb, int64_t delta) {
    try {
        auto subject=decode(a,na), clip=decode(b,nb);
        if (op==3 || op==4) {
            // One micrometre arc error; callers reserve an explicit safety budget.
            subject=InflatePaths(subject,double(delta),JoinType::Round,
                op==4 ? EndType::Round : EndType::Polygon,2,1000);
        }
        Clipper64 engine; engine.AddSubject(subject); engine.AddClip(clip);
        PolyTree64 tree;
        auto type=op==1 ? ClipType::Intersection : op==2 ? ClipType::Difference : ClipType::Union;
        if (!engine.Execute(type,FillRule::NonZero,tree)) return {nullptr,0,1};
        std::vector<int64_t> output{0}; int64_t region=0; visit(output,tree,region);
        auto* memory=static_cast<int64_t*>(std::malloc(output.size()*sizeof(int64_t)));
        if (!memory) return {nullptr,0,2};
        std::memcpy(memory,output.data(),output.size()*sizeof(int64_t));
        return {memory,static_cast<int64_t>(output.size()),0};
    } catch (...) { return {nullptr,0,3}; }
}
void hp_geometry_free(HPGeometryResult result) { std::free(result.data); }
