// Copyright 2015 go-swagger maintainers
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//    http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

module strfmt

import database.sql.driver
import fmt
import "go.mongodb.org/mongo-driver/bson"
import "go.mongodb.org/mongo-driver/bson/bsontype"
import "go.mongodb.org/mongo-driver/bson/primitive" as bsonprim

function init() {
    let id: ObjectId = ObjectId {}
    default.add("bsonobjectid", &id, is_bson_object_id)
}

// IsBSONObjectID returns true when the string is a valid BSON.ObjectId
export function is_bson_object_id(str: string) -> boolean {
    let (_, err) = bsonprim::object_id_from_hex(str)
    return err == nil
}

// ObjectId represents a BSON object ID (alias to go.mongodb.org/mongo-driver/bson/primitive.ObjectID)
//
// swagger:strfmt bsonobjectid
export type ObjectId = bsonprim::ObjectID

// NewObjectId creates a ObjectId from a Hex String
export function new_object_id(hex: string) -> ObjectId {
    let (oid, err) = bsonprim::object_id_from_hex(hex)
    if err != nil {
        panic(err)
    }
    return (oid as ObjectId)
}

// MarshalText turns this instance into text
export function (id: ObjectId).marshal_text() -> ([byte], Error) {
    let oid = (id as bsonprim::ObjectID)
    if oid == bsonprim::nil_object_id {
        return (nil, nil)
    }
    return ((oid.hex() as [byte]), nil)
}

// UnmarshalText hydrates this instance from text
export function (id: &ObjectId).unmarshal_text(data: [byte]) -> Error {
    if data.length() == 0 {
        *id = (bsonprim::nil_object_id as ObjectId)
        return nil
    }
    let oidstr = (data as string)
    let (oid, err) = bsonprim::object_id_from_hex(oidstr)
    if err != nil {
        return err
    }
    *id = (oid as ObjectId)
    return nil
}

// Scan read a value from a database driver
export function (id: &ObjectId).scan(raw: any) -> Error {
    let mutable data: [byte] = nil
    when raw is {
        [byte] as v => {
            data = v
        }
        string as v => {
            data = (v as [byte])
        }
        _ => {
            let v = raw
            return fmt::errorf("cannot sql.Scan() strfmt.URI from: %#v", v)
        }
    }
    return id.unmarshal_text(data)
}

// Value converts a value to a database driver value
export function (id: ObjectId).value() -> (driver::Value, Error) {
    return (((id as bsonprim::ObjectID).hex() as driver::Value), nil)
}

export function (id: ObjectId).string() -> string {
    return (id as bsonprim::ObjectID).hex()
}

// MarshalJSON returns the ObjectId as JSON
export function (id: ObjectId).marshal_json() -> ([byte], Error) {
    return (id as bsonprim::ObjectID).marshal_json()
}

// UnmarshalJSON sets the ObjectId from JSON
export function (id: &ObjectId).unmarshal_json(data: [byte]) -> Error {
    let obj: bsonprim::ObjectID = bsonprim::ObjectID {}
    {
        let err = obj.unmarshal_json(data)
        if err != nil {
            return err
        }
    }
    *id = (obj as ObjectId)
    return nil
}

// MarshalBSON renders the object id as a BSON document
export function (id: ObjectId).marshal_bson() -> ([byte], Error) {
    return bson::marshal(bson::M { "data": (id as bsonprim::ObjectID) })
}

// UnmarshalBSON reads the objectId from a BSON document
export function (id: &ObjectId).unmarshal_bson(data: [byte]) -> Error {
    let obj: struct { export data: bsonprim::ObjectID `json:"Data" xml:"Data,xdefault"` } = struct { export data: bsonprim::ObjectID `json:"Data" xml:"Data,xdefault"` } {}
    {
        let err = bson::unmarshal(data, &obj)
        if err != nil {
            return err
        }
    }
    *id = (obj.data as ObjectId)
    return nil
}

// MarshalBSONValue is an interface implemented by types that can marshal themselves
// into a BSON document represented as bytes. The bytes returned must be a valid
// BSON document if the error is nil.
export function (id: ObjectId).marshal_bson_value() -> (bsontype::Type, [byte], Error) {
    let oid = (id as bsonprim::ObjectID)
    return (bsontype::OBJECT_ID, oid[..], nil)
}

// UnmarshalBSONValue is an interface implemented by types that can unmarshal a
// BSON value representation of themselves. The BSON bytes and type can be
// assumed to be valid. UnmarshalBSONValue must copy the BSON value bytes if it
// wishes to retain the data after returning.
export function (id: &ObjectId).unmarshal_bson_value(tpe: bsontype::Type, data: [byte]) -> Error {
    let oid: bsonprim::ObjectID = bsonprim::ObjectID {}
    oid[..].copy_from(data)
    *id = (oid as ObjectId)
    return nil
}

// DeepCopyInto copies the receiver and writes its value into out.
export function (id: &ObjectId).deep_copy_into(out: &ObjectId) {
    *out = *id
}

// DeepCopy copies the receiver into a new ObjectId.
export function (id: &ObjectId).deep_copy() -> &ObjectId {
    if id == nil {
        return nil
    }
    let out = new(ObjectId)
    id.deep_copy_into(out)
    return out
}
