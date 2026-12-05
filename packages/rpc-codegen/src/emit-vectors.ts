import { Schema } from "effect";
import type {
  ChannelIR,
  ContractIR,
  Field,
  SchemaIR,
  ValueType,
} from "./ir.ts";

type WireValue =
  | string
  | number
  | boolean
  | null
  | WireValue[]
  | { [key: string]: WireValue };

type WireObject = Extract<WireValue, Record<string, unknown>>;

function channelVectors(channel: ChannelIR) {
  const models = new Map(channel.models.map((model) => [model.name, model]));

  function objectSamples(fields: readonly Field[], tag?: string): WireObject[] {
    const choices = fields.map((field) => ({
      ...field,
      samples: samples(field.type),
    }));
    const base = Object.fromEntries(
      choices
        .filter(({ optional }) => !optional)
        .map(({ key, samples }) => [key, samples[0]]),
    );
    if (tag !== undefined) base._tag = tag;
    // Vary one field at a time to cover nested variants without a Cartesian product.
    return [
      base,
      ...choices.flatMap(({ key, optional, samples }) =>
        samples
          .slice(optional ? 0 : 1)
          // Native optionals encode null as an omitted field, which the base covers.
          .filter((sample) => !optional || sample !== null)
          .map((sample) => ({ ...base, [key]: sample })),
      ),
    ];
  }

  function samples(type: ValueType): WireValue[] {
    switch (type.kind) {
      case "string":
        return ["Aonsoku"];
      case "number":
        return [1.25];
      case "int":
        return [4_294_967_297];
      case "boolean":
        return [true, false];
      case "void":
        return [null];
      case "bytes":
        return ["AAH+/w=="];
      case "array":
        return [[], ...samples(type.value).map((sample) => [sample])];
      case "record":
        return [{}, ...samples(type.value).map((value) => ({ sample: value }))];
      case "nullable":
        return [null, ...samples(type.value)];
      case "model": {
        const model = models.get(type.name);
        if (!model) throw new TypeError(`Missing model ${type.name}`);
        switch (model.kind) {
          case "struct":
            return objectSamples(model.fields);
          case "literal":
            return model.variants.map(({ tag }) => tag);
          case "tagged":
          case "error":
            return model.variants.flatMap(({ fields, tag }) =>
              objectSamples(fields, tag),
            );
        }
      }
    }
  }

  function encoded(schema: SchemaIR) {
    const codec = Schema.toCodecJson(
      Schema.make<Schema.ConstraintCodec<unknown>>(schema.ast),
    );
    const decode = Schema.decodeUnknownSync(codec);
    const encode = Schema.encodeSync(codec);
    return [
      ...new Set(
        samples(schema.type).map((sample) =>
          JSON.stringify(encode(decode(sample))),
        ),
      ),
    ].map((json) => JSON.parse(json) as WireValue);
  }

  return {
    channel: channel.channel,
    schemas: Object.fromEntries(
      Object.entries(channel.schemas).map(([name, schema]) => [
        name,
        encoded(schema),
      ]),
    ),
    groups: channel.groups.map(({ member, rpcs }) => ({
      name: member,
      rpcs: rpcs.map(({ tag, stream, payload, success, error }) => ({
        tag,
        stream,
        payload: encoded(payload),
        success: encoded(success),
        ...(error ? { error: encoded(error) } : {}),
      })),
    })),
  };
}

export function emitVectors(contract: ContractIR): string {
  return `${JSON.stringify(
    {
      version: 1,
      core: channelVectors(contract.core),
      host: channelVectors(contract.host),
    },
    null,
    2,
  )}\n`;
}
